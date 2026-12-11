#!/usr/bin/env bash
# Packages the CLI for macOS: a .tar.gz in dist/, with an install script.
#
#   scripts/package-mac.sh VERSION
#
# Run scripts/build-server-mac.sh first. The package is for the machine's
# own architecture (x64 on an Intel Mac).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?usage: package-mac.sh VERSION}"
DIST="$ROOT/dist"
WORK="$ROOT/build/package"
NAME="sonicpi-cli"
case "$(uname -m)" in
  x86_64) ARCH=x64; GOARCH=amd64 ;;
  arm64) ARCH=arm64; GOARCH=arm64 ;;
esac

mkdir -p "$DIST"
rm -rf "$WORK"

echo "==> Go binaries"
(cd "$ROOT" && CGO_ENABLED=0 GOOS=darwin GOARCH=$GOARCH go build -trimpath \
  -ldflags "-s -w -X github.com/AlexDev404/sonic-pi-lsp/internal/version.Version=$VERSION" \
  -o build/bin/ ./cmd/sonicpi ./cmd/sonicpid)

echo "==> Stage"
"$ROOT/scripts/stage.sh" "$WORK/$NAME"
for sh in bash zsh; do
  "$WORK/$NAME/sonicpi" completion $sh > "$WORK/$NAME/sonicpi.$sh"
done
cp "$ROOT/packaging/macos/install.sh" "$WORK/$NAME/"
cp "$ROOT/README.md" "$WORK/$NAME/" 2>/dev/null || true

echo "==> Tarball"
tar -C "$WORK" -czf "$DIST/${NAME}_${VERSION#v}_macos_${ARCH}.tar.gz" "$NAME"
ls -la "$DIST"
