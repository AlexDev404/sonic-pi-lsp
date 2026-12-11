#!/usr/bin/env bash
# Builds the parts of Sonic Pi the CLI runs (everything but the Qt GUI) on
# macOS, from the external/sonic-pi submodule, with Sonic Pi's own mac
# scripts:
#
#   - vcpkg's libsndfile (for aubio), and a private OpenSSL
#   - a relocatable Ruby, bundled in app/server/native/ruby, with the Ruby
#     server's native extensions compiled for it
#   - app/external: aubio_onset and the SuperSonic audio engine
#
# The bundled Ruby is then made self-contained: its OpenSSL is copied in
# next to it and linked relative to it, so the tree runs on a Mac without
# Homebrew. Sonic Pi 5 only.
#
# Needs: Xcode's command line tools, cmake, ninja (optional), pkg-config,
# autoconf/automake/libtool (for vcpkg), Rust, and a Ruby to build Ruby
# with. RUBY_VERSION picks the bundled Ruby (default: Sonic Pi's own).
# MACOSX_DEPLOYMENT_TARGET is the oldest macOS it runs on (default 14.0).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SP="$ROOT/external/sonic-pi"
APP="$SP/app"
BUILD="${BUILD_DIR:-$ROOT/build}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

case "$(uname -m)" in
  x86_64) TRIPLET=x64-osx ;;
  arm64) TRIPLET=arm64-osx ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

if [ ! -f "$APP/mac-build-ruby.sh" ]; then
  echo "external/sonic-pi has no mac-build-ruby.sh: run git submodule update --init --recursive (Sonic Pi 5 is needed)" >&2
  exit 1
fi
if [ ! -f "$APP/external/supersonic/CMakeLists.txt" ]; then
  echo "app/external/supersonic is empty: run git submodule update --init --recursive" >&2
  exit 1
fi

echo "==> patches/"
"$ROOT/scripts/apply-patches.sh"

echo "==> vcpkg (libsndfile for aubio, $TRIPLET)"
"$APP/mac-pre-vcpkg.sh"

echo "==> OpenSSL"
"$APP/mac-build-openssl.sh"

# Sonic Pi's script builds Ruby from a source tree; its default version is
# the one Sonic Pi's own release bundles.
RUBY_VERSION="${RUBY_VERSION:-$(sed -n 's/.*RUBY_VERSION:-\([0-9][0-9.]*\)}.*/\1/p' "$APP/mac-build-ruby.sh" | head -1)}"
echo "==> Ruby $RUBY_VERSION (bundled in app/server/native/ruby)"
SRC="$BUILD/ruby-src"
if [ ! -x "$SRC/ruby-$RUBY_VERSION/configure" ]; then
  mkdir -p "$SRC"
  curl -fL --retry 3 -o "$SRC/ruby.tar.gz" \
    "https://cache.ruby-lang.org/pub/ruby/${RUBY_VERSION%.*}/ruby-$RUBY_VERSION.tar.gz"
  tar -xzf "$SRC/ruby.tar.gz" -C "$SRC"
fi
RUBY_VERSION="$RUBY_VERSION" "$APP/mac-build-ruby.sh" "$SRC/ruby-$RUBY_VERSION"

echo "==> app/external (aubio_onset, SuperSonic)"
GEN=()
command -v ninja >/dev/null && GEN=(-G Ninja)
cmake "${GEN[@]}" -S "$APP/external" -B "$BUILD/external" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_TOOLCHAIN_FILE="$APP/vcpkg/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_TARGET_TRIPLET="$TRIPLET" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET"
cmake --build "$BUILD/external" --config Release -j "$JOBS"

echo "==> Relocate the bundled Ruby's OpenSSL"
NATIVE="$APP/server/native"
RUBYLIB="$NATIVE/ruby/lib"
OPENSSL="$APP/external/openssl-build/install/lib"
for lib in libssl.3.dylib libcrypto.3.dylib; do
  install -m 755 "$OPENSSL/$lib" "$RUBYLIB/$lib"
  install_name_tool -id "@rpath/$lib" "$RUBYLIB/$lib"
done
machos() {
  find "$NATIVE" -type f \( -name '*.bundle' -o -name '*.dylib' -o -perm -u+x \) -print0 |
    while IFS= read -r -d '' f; do
      file -b "$f" | grep -q Mach-O && printf '%s\n' "$f"
    done
}
# Every reference to the build tree's OpenSSL becomes a path relative to
# the file that loads it.
while IFS= read -r f; do
  changed=0
  while IFS= read -r dep; do
    case "$dep" in
      "$OPENSSL"/*|@rpath/libssl.3.dylib|@rpath/libcrypto.3.dylib) ;;
      *) continue ;;
    esac
    base="$(basename "$dep")"
    rel="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$RUBYLIB" "$(dirname "$f")")"
    install_name_tool -change "$dep" "@loader_path/$rel/$base" "$f"
    changed=1
  done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
  if [ "$changed" = 1 ]; then
    codesign --force --sign - "$f" 2>/dev/null
    echo "  ${f#"$NATIVE"/}"
  fi
done < <(machos)

# Nothing may load from Homebrew, /usr/local or this build tree.
bad=""
while IFS= read -r f; do
  if otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -qE "^(/opt/homebrew|/usr/local|/opt/local|$ROOT)"; then
    bad="$bad\n--- ${f#"$NATIVE"/}\n$(otool -L "$f" | tail -n +2 | grep -E "/opt/homebrew|/usr/local|/opt/local|$ROOT")"
  fi
done < <(machos)
if [ -n "$bad" ]; then
  printf 'These link outside the bundle:%b\n' "$bad" >&2
  exit 1
fi
"$NATIVE/ruby/bin/ruby" -ropenssl -rpsych -e 'puts "#{RUBY_DESCRIPTION}, #{OpenSSL::OPENSSL_LIBRARY_VERSION}"'

echo "==> Done. The server is ready to run from $SP"
