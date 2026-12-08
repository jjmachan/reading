#!/usr/bin/env bash
# Render this repo's KOReader setup in a headless emulator at Kobo Libra Colour
# resolution and save screenshots to emulator/out/.
#
#   ./emulator/run.sh
#
# Uses the Nix dev shell for tools (re-enters it if needed) and Docker for the runtime.
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$SELF")/.."

if [ -z "${IN_NIX_SHELL:-}" ]; then
    # The flake is at the top of the repo, two folders above kobo/look.
    exec nix develop "$PWD/../.." --command "$SELF" "$@"
fi

REPO=$PWD
EMU=$REPO/emulator
CACHE=$EMU/.cache
RUN=$EMU/.run
OUT=$EMU/out
KO_VERSION=v2026.07.1
PT_TAG=2026.07-v3.8.3
PT_ZIP=ProjectTitle-2026-07-01-v3-8-3.zip
# Settings, Project: Title cache (with covers) and per-book settings to start from.
# DEMO=1 uses a generated public-domain library instead (for README screenshots).
BACKUP=${BACKUP:-$REPO/backups/2026-10-29-before-swiss}

mkdir -p "$CACHE" "$OUT"

# 1. Downloads (cached)
if [ ! -d "$CACHE/lib/koreader" ]; then
    gh release download -R koreader/koreader "$KO_VERSION" -p "koreader-linux-arm64-$KO_VERSION.tar.xz" -D "$CACHE" --clobber
    tar -xJf "$CACHE/koreader-linux-arm64-$KO_VERSION.tar.xz" -C "$CACHE"
fi
if [ ! -f "$CACHE/$PT_ZIP" ]; then
    gh release download -R joshuacant/ProjectTitle "$PT_TAG" -p "$PT_ZIP" -D "$CACHE" --clobber
fi

# 2. Fresh KOReader copy with our plugin, fonts, patches and settings
rm -rf "$RUN" "$OUT"/*.png
mkdir -p "$RUN/onboard/Books"
cp -R "$CACHE/lib/koreader" "$RUN/koreader"
K=$RUN/koreader
unzip -q "$CACHE/$PT_ZIP" -d "$K/plugins/"
mkdir -p "$K/patches" "$K/settings"
cp -R "$REPO/fonts/intertight" "$REPO/fonts/literata" "$K/fonts/"
cp "$REPO"/patches/2-*.lua "$K/patches/"
cp "$EMU"/driver/*.lua "$K/patches/"
if [ "${DEMO:-}" = 1 ]; then
    # Demo library of public-domain classics (README screenshots): fresh settings,
    # no personal data.
    # (quickstart and color notice marked as seen: they would cover the screenshots;
    # Cover Browser off, as Project: Title requires; Project: Title's first-run setup
    # marked done, or it resets its settings and replays its migrations)
    printf 'return {\n    ["color_rendering"] = true,\n    ["quickstart_shown_version"] = 202607010000,\n    ["aaaProjectTitle_initial_default_setup_done2"] = true,\n    ["plugins_disabled"] = {\n        ["coverbrowser"] = true,\n    },\n    ["footer"] = {\n    },\n}\n' > "$K/settings.reader.lua"
    sqlite3 "$K/settings/PT_bookinfo_cache.sqlite3" \
        "CREATE TABLE config (key TEXT PRIMARY KEY, value TEXT);
         INSERT INTO config VALUES ('config_version', '6'), ('show_progress_in_mosaic', 'Y'),
                                   ('unified_display_mode', 'Y');"
    python scripts/make_demo_library.py "$RUN/onboard/Books"
    SCENARIO=readme
    EXTRA=(--set "screensaver_message=Towards Truth Seeking...")
elif [ -n "${SHELF:-}" ]; then
    # SHELF=<folder of .epub files>: the Shelf as sleep sync delivers it, one flat
    # hidden folder of real books, with the settings from BACKUP. Project: Title
    # extracts the covers itself on first view.
    cp "$BACKUP/settings.reader.lua" "$K/"
    cp "$BACKUP/PT_bookinfo_cache.sqlite3" "$K/settings/"
    [ -f "$BACKUP/statistics.sqlite3" ] && cp "$BACKUP/statistics.sqlite3" "$K/settings/"
    mkdir -p "$RUN/onboard/.shelf"
    cp "$SHELF"/*.epub "$RUN/onboard/.shelf/"
    SCENARIO=shelf
    HOME_DIR=/mnt/onboard/.shelf
    TEST_BOOK="$HOME_DIR/$(ls "$RUN/onboard/.shelf" | sed -n 7p)"
    EXTRA=()
else
    cp "$BACKUP/settings.reader.lua" "$K/"
    cp "$BACKUP/PT_bookinfo_cache.sqlite3" "$K/settings/"
    [ -f "$BACKUP/statistics.sqlite3" ] && cp "$BACKUP/statistics.sqlite3" "$K/settings/"
    # Books: empty files named like the real library (covers come from Project: Title's
    # cache), their per-book settings, and a real test book to open.
    sqlite3 "$K/settings/PT_bookinfo_cache.sqlite3" \
        "SELECT filename FROM bookinfo WHERE directory = '/mnt/onboard/Books/';" |
    while IFS= read -r f; do : > "$RUN/onboard/Books/$f"; done
    cp -R "$BACKUP"/books-sdr/* "$RUN/onboard/Books/"
    python scripts/make_test_epub.py "$RUN/onboard/Books/Walden.epub"
    SCENARIO=default
    EXTRA=()
fi
HOME_DIR=${HOME_DIR:-/mnt/onboard/Books}
python scripts/apply_settings.py --koreader "$K" --books "$RUN/onboard/Books" \
    --set "home_dir=$HOME_DIR" --set "lastdir=$HOME_DIR" "${EXTRA[@]}"

# 3. Run
docker build -q -t kobo-reader-emu "$EMU" >/dev/null
docker run --rm \
    -v "$K:/ko-src:ro" -v "$RUN/onboard:/mnt/onboard" -v "$OUT:/out" \
    -e KO_SCENARIO="$SCENARIO" -e KO_TEST_BOOK="${TEST_BOOK:-/mnt/onboard/Books/Walden.epub}" \
    -e EMULATE_READER_W=1264 -e EMULATE_READER_H=1680 -e EMULATE_READER_DPI=300 \
    kobo-reader-emu > "$OUT/koreader.log" 2>&1 || true

echo "Screenshots:"
ls -1 "$OUT"/*.png 2>/dev/null || { echo "none - see $OUT/koreader.log"; tail -30 "$OUT/koreader.log"; exit 1; }
grep -E "Patching failed|emu-driver: step|ERROR" "$OUT/koreader.log" || true
