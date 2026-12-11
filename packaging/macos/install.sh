#!/usr/bin/env bash
# Installs sonicpi from the macOS release tarball. Run from the unpacked
# sonicpi-cli directory:
#
#   ./install.sh            for this user: ~/.local/lib/sonicpi-cli, ~/.local/bin
#   sudo ./install.sh       for everyone:  /usr/local/lib/sonicpi-cli, /usr/local/bin
#
# A per-user install also registers the service as a launchd user agent
# (sonicpi service install), so it starts at login.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(id -u)" = 0 ]; then
  DEST=/usr/local/lib/sonicpi-cli
  BIN=/usr/local/bin
else
  DEST="$HOME/.local/lib/sonicpi-cli"
  BIN="$HOME/.local/bin"
fi

echo "Installing to $DEST"
rm -rf "$DEST"
mkdir -p "$DEST" "$BIN"
cp -R "$SRC/sonicpi" "$SRC/sonicpid" "$SRC/lint" "$SRC/sonic-pi" "$DEST/"
# A tarball downloaded with a browser is quarantined, and Gatekeeper would
# refuse each unsigned binary in it.
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
ln -sf "$DEST/sonicpi" "$BIN/sonicpi"
ln -sf "$DEST/sonicpid" "$BIN/sonicpid"

if [ "$(id -u)" = 0 ]; then
  echo "Each user can run \`sonicpi service install\` to start the service at login;"
  echo "otherwise sonicpi starts it when it needs it."
elif "$DEST/sonicpi" service install; then
  :
else
  echo "Could not register the launchd agent: sonicpi will start the service when it needs it."
fi

case ":$PATH:" in
  *":$BIN:"*) ;;
  *) echo "Add $BIN to your PATH to run sonicpi (for zsh: echo 'export PATH=\"$BIN:\$PATH\"' >> ~/.zprofile)." ;;
esac
echo "Done. Try: sonicpi doctor"
