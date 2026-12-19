#!/usr/bin/env bash
#
# Installs clean-your-mac.
#
#   curl -fsSL https://raw.githubusercontent.com/LittleBoy9/clean-your-mac/main/install.sh | bash
#
# Installs to /usr/local/bin (asks for your password if that folder needs it),
# or to ~/.local/bin if you set NO_SUDO=1. Set PREFIX to choose another place.

set -eu

URL="https://raw.githubusercontent.com/LittleBoy9/clean-your-mac/main/clean-your-mac.sh"
NAME="clean-your-mac"

if [ "$(uname -s)" != Darwin ]; then
  echo "clean-your-mac only runs on macOS." >&2
  exit 1
fi

tmp=$(mktemp "${TMPDIR:-/tmp}/clean-your-mac.XXXXXX")
trap 'rm -f "$tmp"' EXIT

echo "Downloading clean-your-mac…"
curl -fsSL "$URL" -o "$tmp"
IFS= read -r first <"$tmp" || first=""
if [ "$first" != "#!/usr/bin/env bash" ] || ! grep -q '^VERSION=' "$tmp"; then
  echo "The download doesn't look right. Nothing was installed." >&2
  exit 1
fi
chmod 755 "$tmp"

if [ -n "${PREFIX:-}" ]; then
  dir="$PREFIX/bin"; mkdir -p "$dir"; install -m 755 "$tmp" "$dir/$NAME"
elif [ -d /usr/local/bin ] && [ -w /usr/local/bin ]; then
  dir=/usr/local/bin; install -m 755 "$tmp" "$dir/$NAME"
elif [ "${NO_SUDO:-0}" != 1 ] && { : </dev/tty; } 2>/dev/null; then
  dir=/usr/local/bin
  echo "Installing to $dir (your password may be needed)…"
  sudo mkdir -p "$dir" </dev/tty
  sudo install -m 755 "$tmp" "$dir/$NAME" </dev/tty
else
  dir="$HOME/.local/bin"; mkdir -p "$dir"; install -m 755 "$tmp" "$dir/$NAME"
fi

version=$("$dir/$NAME" --version 2>/dev/null || true)
echo ""
echo "✓ Installed ${version:-$NAME} to $dir/$NAME"

case ":$PATH:" in
  *":$dir:"*) echo "  Run it with:  $NAME" ;;
  *)
    echo "  $dir is not on your PATH yet. Add it with:"
    echo "    echo 'export PATH=\"$dir:\$PATH\"' >> ~/.zshrc && source ~/.zshrc"
    echo "  Then run:  $NAME"
    ;;
esac
