#!/bin/sh
# Installs the ToDoz bundle for the current user: no root needed.
# Run it from inside the unpacked bundle folder (the one that holds the "todoz" program).
set -e
here="$(cd "$(dirname "$0")" && pwd)"
[ -x "$here/todoz" ] || { echo "Run this from the ToDoz bundle folder (todoz not found next to it)."; exit 1; }
dest="${XDG_DATA_HOME:-$HOME/.local/share}"
mkdir -p "$dest/todoz" "$dest/applications" "$dest/icons/hicolor/512x512/apps" "$HOME/.local/bin"
cp -r "$here"/. "$dest/todoz/"
cp "$here/data/dev.polla.todoz.png" "$dest/icons/hicolor/512x512/apps/dev.polla.todoz.png"
ln -sf "$dest/todoz/todoz" "$HOME/.local/bin/todoz"
sed "s|^Exec=todoz|Exec=$dest/todoz/todoz|" "$here/dev.polla.todoz.desktop" > "$dest/applications/dev.polla.todoz.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$dest/applications" || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q "$dest/icons/hicolor" || true
echo "ToDoz is installed. Open it from your app menu, or run: todoz"
