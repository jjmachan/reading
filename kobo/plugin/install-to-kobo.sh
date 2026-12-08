#!/usr/bin/env bash
# Copy the plugin's Lua files to a Kobo plugged in over USB.
# It leaves the Syncthing program and Syncthing's settings on the Kobo alone.
#
#   ./install-to-kobo.sh [mount point, default /Volumes/KOBOeReader]
set -euo pipefail
KOBO="${1:-/Volumes/KOBOeReader}"
DEST="$KOBO/.adds/koreader/plugins/syncthing.koplugin"

if [ ! -d "$KOBO/.adds/koreader" ]; then
  echo "No KOReader found at $KOBO. Is the Kobo plugged in and showing as a USB drive?"
  exit 1
fi
if [ ! -f "$DEST/syncthing" ]; then
  echo "Warning: there is no Syncthing program at $DEST/syncthing. The plugin stays switched off without it."
fi

cd "$(dirname "$0")"
mkdir -p "$DEST"
# -X: do not copy extended attributes, so macOS leaves no "._" files on the Kobo's FAT storage.
for f in _meta.lua main.lua sleepsync_*.lua; do
  cp -X "$f" "$DEST/$f"
done
cp -X ../../LICENSE "$DEST/LICENSE"
find "$DEST" -maxdepth 1 -name '._*' -delete
echo "Installed these files to $DEST:"
ls "$DEST" | grep -v '^syncthing$' | sed 's/^/  /'
echo "Eject the Kobo before unplugging it."
