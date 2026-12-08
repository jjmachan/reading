#!/usr/bin/env bash
# Copy this repo's patches and fonts to the Kobo (mounted over USB).
#
#   ./scripts/deploy.sh             # patches + fonts
#   ./scripts/deploy.sh --settings  # also apply status bar / grid / reading font settings
#
# Close KOReader's USB screen only after this finishes, then eject the Kobo.
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$SELF")/.."

if [ -z "${IN_NIX_SHELL:-}" ]; then
    # The flake is at the top of the repo, two folders above kobo/look.
    exec nix develop "$PWD/../.." --command "$SELF" "$@"
fi

KOBO=${KOBO:-/Volumes/KOBOeReader}
KO=$KOBO/.adds/koreader
[ -d "$KO" ] || { echo "Kobo not mounted at $KOBO"; exit 1; }

for f in patches/2-*.lua; do luajit -bl "$f" >/dev/null; done
mkdir -p "$KO/patches" "$KO/fonts"
cp patches/2-*.lua "$KO/patches/"
cp -R fonts/intertight fonts/literata "$KO/fonts/"
echo "patches and fonts copied"

if [ "${1:-}" = "--settings" ]; then
    stamp=$(date +%Y-%m-%d-%H%M)
    mkdir -p "backups/$stamp"
    cp "$KO/settings.reader.lua" "$KO/settings/PT_bookinfo_cache.sqlite3" "backups/$stamp/"
    cp "$KO/settings/statistics.sqlite3" "backups/$stamp/" 2>/dev/null || true
    python scripts/apply_settings.py --koreader "$KO" --books "$KOBO/Books"
    echo "settings applied (previous copies in backups/$stamp)"
fi
sync
