"""Apply the Swiss Grid + Spread settings to a KOReader install.

Used for both the Kobo (mounted over USB) and the emulator copy.

    python scripts/apply_settings.py --koreader /Volumes/KOBOeReader/.adds/koreader \
        --books /Volumes/KOBOeReader/Books
"""
import argparse
import glob
import re
import sqlite3

STATUS_ITEMS = [
    "page_progress", "pages_left_book", "time", "pages_left", "battery", "percentage",
    "book_time_to_read", "chapter_time_to_read", "frontlight", "mem_usage", "wifi_status",
    "book_title", "book_chapter", "bookmark_count", "frontlight_warmth", "custom_text",
    "book_author", "page_turning_inverted", "dynamic_filler", "additional_content",
]

# Status bar: only "chapter_progress" is on; 2-spread-statusbar.lua draws the whole line from it.
FOOTER = {k: False for k in STATUS_ITEMS} | {
    "chapter_progress": True,
    "all_at_once": True,
    "align": "center",
    "auto_refresh_time": True,
    "disable_progress_bar": False,
    "progress_bar_position": "above",
    "progress_style_thin": False,  # chapter marks are only drawn on the "thick" style
    "progress_style_thick_height": 4,
    "toc_markers": True,
    "chapter_progress_bar": False,
    "text_font_face": "./fonts/intertight/InterTight-Medium.ttf",
    "text_font_bold": False,
    "text_font_size": 14,
}

PROJECT_TITLE = {
    "filemanager_display_mode": "mosaic_image",
    "history_display_mode": "mosaic_image",
    "collection_display_mode": "mosaic_image",
    "nb_cols_portrait": 4,
    "nb_rows_portrait": 3,
    "force_max_progressbars": "Y",
    "hide_file_info": "Y",  # progress strips are only drawn with file info hidden
    "reverse_footer": "Y",
}

READING_FONT = "Literata"

# Sleep screen: Book status page (2-sleep-screen.lua); it draws the message itself,
# so KOReader's own message box is turned off.
TOP_LEVEL = {
    "screensaver_type": "bookstatus",
    "screensaver_show_message": False,
    # Library order: most recently read first (2-swiss-grid.lua breaks ties by name).
    "collate": "access",
    "reverse_collate": False,
}


def lua(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(v)
    return '"' + v + '"'


def apply_reader_settings(path, extra=None):
    lines = open(path, encoding="utf-8").read().split("\n")
    start = lines.index('    ["footer"] = {')
    end = next(i for i in range(start + 1, len(lines)) if lines[i] == "    },")
    seen = set()
    for i in range(start + 1, end):
        m = re.match(r'^        \["([a-z_]+)"\] = (.*),$', lines[i])
        if m and m.group(1) in FOOTER:
            k = m.group(1)
            lines[i] = f'        ["{k}"] = {lua(FOOTER[k])},'
            seen.add(k)
    lines[end:end] = [f'        ["{k}"] = {lua(v)},' for k, v in FOOTER.items() if k not in seen]

    top = {"cre_font": READING_FONT} | TOP_LEVEL | (extra or {})
    for k, v in top.items():
        line = f'    ["{k}"] = {lua(v)},'
        idx = next((i for i, l in enumerate(lines) if l.startswith(f'    ["{k}"] =')), None)
        if idx is None:
            lines.insert(lines.index("return {") + 1, line)
        else:
            lines[idx] = line
    open(path, "w", encoding="utf-8").write("\n".join(lines))


def apply_project_title(db_path):
    db = sqlite3.connect(db_path)
    for k, v in PROJECT_TITLE.items():
        db.execute("INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)", (k, v))
    db.commit()
    db.close()


def switch_book_fonts(books_dir, old="Noto Serif"):
    changed = 0
    for f in glob.glob(f"{books_dir}/*.sdr/metadata.*.lua"):
        s = open(f, encoding="utf-8").read()
        if f'["font_face"] = "{old}"' in s:
            s = s.replace(f'["font_face"] = "{old}"', f'["font_face"] = "{READING_FONT}"')
            open(f, "w", encoding="utf-8").write(s)
            changed += 1
    return changed


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--koreader", required=True, help="KOReader directory (holds settings.reader.lua)")
    ap.add_argument("--books", help="Books folder; books on Noto Serif are switched to Literata")
    ap.add_argument("--set", action="append", default=[], metavar="KEY=VALUE",
                    help="extra top-level setting (string values), e.g. home_dir=/mnt/onboard/Books")
    args = ap.parse_args()
    extra = dict(kv.split("=", 1) for kv in args.set)
    apply_reader_settings(f"{args.koreader}/settings.reader.lua", extra)
    apply_project_title(f"{args.koreader}/settings/PT_bookinfo_cache.sqlite3")
    print("settings.reader.lua and Project: Title settings updated")
    if args.books:
        print(f"books switched to {READING_FONT}: {switch_book_fonts(args.books)}")


if __name__ == "__main__":
    main()
