#!/usr/bin/env python3
"""KOReader highlight ingest: .sdr sidecars -> SQLite -> Markdown.

Scans a synced shelf for KOReader sidecar files (<Book>.sdr/metadata.<ext>.lua),
parses the annotations out of the Lua table, mirrors them into SQLite, and
renders one Markdown page per book into the output directory.

A page is a workbook: boxes of highlights that this program rebuilds, and a
space under each chapter for the reader's own words, which it reads back from
the page and never changes. See "Markdown rendering" below.

Stdlib only. Sidecars are pure `return { ... }` Lua literals, so a small
recursive-descent parser is enough — no Lua runtime, nothing is executed.

Formats handled:
  * unified `annotations` array (KOReader >= v2024.05) — preferred
  * legacy `highlight` + `bookmarks` tables — backfill for books not opened
    since the migration. When both exist, only `annotations` is read (the
    migration copies rather than moves, so reading both would duplicate).

Idempotency / change handling:
  * sidecars are skipped when (mtime, size) matches the last ingest
  * a book's highlights are fully replaced on each parse (edits + deletions
    on the device propagate); books whose sidecar disappears keep their rows
    (removing a book from the device shouldn't erase its notes)
  * one page per title and first author: the same book read from two files
    (two content hashes, so two rows in `books`) shares a page
  * markdown files are rewritten only when their bytes actually change
  * output is a function of the database, the reader's text in the page, and
    today's date (a chapter read today is marked "new today")
"""

import argparse
import hashlib
import os
import re
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

# --------------------------------------------------------------------------
# Minimal Lua table-literal parser (SLPP-style)
# --------------------------------------------------------------------------


class LuaParseError(Exception):
    pass


class LuaParser:
    """Parses the `return { ... }` literal DocSettings serializes."""

    def __init__(self, text):
        self.s = text
        self.i = 0
        self.n = len(text)

    def parse(self):
        self._ws()
        if self.s.startswith("return", self.i):
            self.i += len("return")
        self._ws()
        val = self._value()
        self._ws()
        return val

    def _err(self, msg):
        line = self.s.count("\n", 0, self.i) + 1
        raise LuaParseError(f"{msg} at line {line}")

    def _ws(self):
        while self.i < self.n:
            c = self.s[self.i]
            if c in " \t\r\n":
                self.i += 1
            elif self.s.startswith("--", self.i):
                # long comment --[[ ... ]] or line comment
                if self.s.startswith("--[[", self.i):
                    end = self.s.find("]]", self.i + 4)
                    if end == -1:
                        self._err("unterminated long comment")
                    self.i = end + 2
                else:
                    nl = self.s.find("\n", self.i)
                    self.i = self.n if nl == -1 else nl + 1
            else:
                return

    def _value(self):
        self._ws()
        if self.i >= self.n:
            self._err("unexpected end of input")
        c = self.s[self.i]
        if c == "{":
            return self._table()
        if c in "\"'":
            return self._string(c)
        if c == "[" and self.s.startswith(("[[", "[="), self.i):
            return self._long_string()
        for word, val in (("true", True), ("false", False), ("nil", None)):
            if self.s.startswith(word, self.i):
                self.i += len(word)
                return val
        return self._number()

    def _string(self, quote):
        self.i += 1  # opening quote
        out = bytearray()  # \ddd escapes are raw bytes (often UTF-8 sequences)
        while self.i < self.n:
            c = self.s[self.i]
            if c == quote:
                self.i += 1
                return out.decode("utf-8", errors="replace")
            if c == "\\":
                self.i += 1
                e = self.s[self.i]
                mapped = {"n": "\n", "t": "\t", "r": "\r", "a": "\a", "b": "\b",
                          "f": "\f", "v": "\v", "\\": "\\", '"': '"', "'": "'",
                          "\n": "\n"}
                if e in mapped:
                    out += mapped[e].encode()
                    self.i += 1
                elif e.isdigit():  # \ddd decimal escape (up to 3 digits)
                    j = self.i
                    while j < self.i + 3 and j < self.n and self.s[j].isdigit():
                        j += 1
                    out.append(int(self.s[self.i:j]) & 0xFF)
                    self.i = j
                else:
                    self._err(f"unknown escape \\{e}")
            else:
                out += c.encode("utf-8")
                self.i += 1
        self._err("unterminated string")

    def _long_string(self):
        m = re.match(r"\[(=*)\[", self.s[self.i:])
        if not m:
            self._err("malformed long string")
        close = "]" + m.group(1) + "]"
        start = self.i + m.end()
        end = self.s.find(close, start)
        if end == -1:
            self._err("unterminated long string")
        self.i = end + len(close)
        body = self.s[start:end]
        return body[1:] if body.startswith("\n") else body

    def _number(self):
        m = re.match(r"-?(0[xX][0-9a-fA-F]+|\d+\.?\d*([eE][+-]?\d+)?|\.\d+)",
                     self.s[self.i:])
        if not m:
            self._err(f"unexpected character {self.s[self.i]!r}")
        tok = m.group(0)
        self.i += len(tok)
        if tok.lower().startswith(("0x", "-0x")):
            return int(tok, 16)
        return float(tok) if any(c in tok for c in ".eE") else int(tok)

    def _table(self):
        self.i += 1  # {
        d = {}
        arr_index = 1
        while True:
            self._ws()
            if self.i >= self.n:
                self._err("unterminated table")
            c = self.s[self.i]
            if c == "}":
                self.i += 1
                break
            if c == "[":
                if self.s.startswith(("[[", "[="), self.i):
                    key = arr_index  # long string as array value
                    arr_index += 1
                    val = self._long_string()
                else:
                    self.i += 1
                    key = self._value()
                    self._ws()
                    if self.s[self.i] != "]":
                        self._err("expected ]")
                    self.i += 1
                    self._ws()
                    if self.s[self.i] != "=":
                        self._err("expected =")
                    self.i += 1
                    val = self._value()
            else:
                m = re.match(r"[A-Za-z_]\w*", self.s[self.i:])
                save = self.i
                if m:
                    self.i += m.end()
                    self._ws()
                    if self.i < self.n and self.s[self.i] == "=" and not \
                            self.s.startswith("==", self.i):
                        self.i += 1
                        key = m.group(0)
                        val = self._value()
                    else:  # bare word value (true/false/nil already handled)
                        self.i = save
                        key = arr_index
                        arr_index += 1
                        val = self._value()
                else:
                    key = arr_index
                    arr_index += 1
                    val = self._value()
            d[key] = val
            self._ws()
            if self.i < self.n and self.s[self.i] in ",;":
                self.i += 1
        return self._listify(d)

    @staticmethod
    def _listify(d):
        """A table whose keys are exactly 1..n becomes a Python list."""
        if d and all(isinstance(k, int) for k in d) and \
                sorted(d) == list(range(1, len(d) + 1)):
            return [d[k] for k in sorted(d)]
        return d


def parse_lua_file(path):
    return LuaParser(path.read_text(encoding="utf-8", errors="replace")).parse()


# --------------------------------------------------------------------------
# Sidecar -> normalized highlights
# --------------------------------------------------------------------------

# Legacy bookmarks auto-generate their `text` as "Page N <snippet> @ <datetime>";
# anything else in that field is a user-written note.
_AUTOGEN_NOTE = re.compile(r"^Page \d+ .* @ \d{4}-\d{2}-\d{2}", re.DOTALL)


def _as_list(v):
    if isinstance(v, list):
        return v
    if isinstance(v, dict):
        return list(v.values())
    return []


def extract(sidecar):
    """Returns (book_meta, [highlight dicts]) from a parsed sidecar table."""
    if not isinstance(sidecar, dict):
        raise LuaParseError("sidecar root is not a table")

    props = sidecar.get("doc_props") or {}
    meta = {
        "title": (props.get("title") or "").strip(),
        "authors": (props.get("authors") or "").strip(),
        "md5": sidecar.get("partial_md5_checksum") or "",
    }

    entries = []
    annotations = sidecar.get("annotations")
    if annotations is not None:
        for ord_, a in enumerate(_as_list(annotations)):
            if not isinstance(a, dict):
                continue
            text = (a.get("text") or "").strip()
            # entries without pos0 are dogear bookmarks, not highlights
            if not text or a.get("pos0") is None:
                continue
            page = a.get("pageno", a.get("page"))
            entries.append({
                "datetime": a.get("datetime") or "",
                "ord": ord_,
                "page": page if isinstance(page, (int, float)) else None,
                "chapter": (a.get("chapter") or "").strip(),
                "text": text,
                "note": (a.get("note") or "").strip(),
                "color": a.get("color") or "",
                "drawer": a.get("drawer") or "",
            })
        return meta, entries

    # Legacy: highlight[pageno] = [ {datetime,text,pos0,...}, ... ] with user
    # notes living in the parallel bookmarks table, matched by datetime.
    notes_by_dt = {}
    chapter_by_dt = {}
    for b in _as_list(sidecar.get("bookmarks")):
        if not isinstance(b, dict) or not b.get("datetime"):
            continue
        chapter_by_dt[b["datetime"]] = (b.get("chapter") or "").strip()
        note = (b.get("text") or "").strip()
        if note and not _AUTOGEN_NOTE.match(note):
            notes_by_dt[b["datetime"]] = note

    entries = []
    highlight = sidecar.get("highlight")
    pages = highlight.items() if isinstance(highlight, dict) else \
        enumerate(highlight or [], start=1)
    for pageno, page_entries in sorted(pages, key=lambda kv: str(kv[0])):
        for h in _as_list(page_entries):
            if not isinstance(h, dict):
                continue
            text = (h.get("text") or "").strip()
            if not text:
                continue
            dt = h.get("datetime") or ""
            entries.append({
                "datetime": dt,
                "ord": None,
                "page": pageno if isinstance(pageno, (int, float)) else None,
                "chapter": (h.get("chapter") or "").strip() or
                           chapter_by_dt.get(dt, ""),
                "text": text,
                "note": notes_by_dt.get(dt, ""),
                "color": "",
                "drawer": h.get("drawer") or "",
            })
    entries.sort(key=lambda e: (e["page"] or 0, e["datetime"]))
    for ord_, e in enumerate(entries):
        e["ord"] = ord_
    return meta, entries


# --------------------------------------------------------------------------
# SQLite mirror
# --------------------------------------------------------------------------

SCHEMA = """
CREATE TABLE IF NOT EXISTS books(
  id      INTEGER PRIMARY KEY,
  key     TEXT UNIQUE NOT NULL,   -- partial_md5_checksum, else sdr path
  title   TEXT NOT NULL,
  authors TEXT NOT NULL,
  sdr_path TEXT NOT NULL,
  md5     TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS highlights(
  id       INTEGER PRIMARY KEY,
  book_id  INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
  datetime TEXT NOT NULL,
  ord      INTEGER NOT NULL,
  page     INTEGER,
  chapter  TEXT NOT NULL DEFAULT '',
  text     TEXT NOT NULL,
  note     TEXT NOT NULL DEFAULT '',
  color    TEXT NOT NULL DEFAULT '',
  drawer   TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS files(  -- seen-markers for unchanged-sidecar skip
  path  TEXT PRIMARY KEY,
  mtime REAL NOT NULL,
  size  INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS yours(  -- the reader's own text, per page and chapter
  page    TEXT NOT NULL,
  key     TEXT NOT NULL,          -- chapter name, or BOOK_KEY
  text    TEXT NOT NULL,          -- exactly as it stands in the page
  changed TEXT NOT NULL,          -- when a change was last seen, local time
  PRIMARY KEY(page, key)
);
CREATE TABLE IF NOT EXISTS yours_history(  -- reader's text that was replaced
  page     TEXT NOT NULL,
  key      TEXT NOT NULL,
  text     TEXT NOT NULL,
  replaced TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS pages(  -- what this program last wrote
  name TEXT PRIMARY KEY,
  sha  TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS page_history(  -- versions of a page it did not write
  name    TEXT NOT NULL,
  sha     TEXT NOT NULL,
  content TEXT NOT NULL,
  seen    TEXT NOT NULL,
  PRIMARY KEY(name, sha)
);
"""


def ingest_sidecar(con, lua_path, shelf):
    rel = str(lua_path.relative_to(shelf))
    st = lua_path.stat()
    row = con.execute("SELECT mtime, size FROM files WHERE path=?",
                      (rel,)).fetchone()
    if row and tuple(row) == (st.st_mtime, st.st_size):
        return False  # unchanged since last ingest

    meta, entries = extract(parse_lua_file(lua_path))
    sdr_rel = str(lua_path.parent.relative_to(shelf))
    title = meta["title"] or lua_path.parent.name.removesuffix(".sdr")
    key = meta["md5"] or sdr_rel

    cur = con.execute(
        """INSERT INTO books(key, title, authors, sdr_path, md5)
           VALUES(?,?,?,?,?)
           ON CONFLICT(key) DO UPDATE SET
             title=excluded.title, authors=excluded.authors,
             sdr_path=excluded.sdr_path, md5=excluded.md5
           RETURNING id""",
        (key, title, meta["authors"], sdr_rel, meta["md5"]))
    book_id = cur.fetchone()[0]

    # Full replace per book: device-side edits and deletions both propagate.
    con.execute("DELETE FROM highlights WHERE book_id=?", (book_id,))
    con.executemany(
        """INSERT INTO highlights
             (book_id, datetime, ord, page, chapter, text, note, color, drawer)
           VALUES(?,?,?,?,?,?,?,?,?)""",
        [(book_id, e["datetime"], e["ord"], e["page"], e["chapter"],
          e["text"], e["note"], e["color"], e["drawer"]) for e in entries])
    con.execute(
        "INSERT OR REPLACE INTO files(path, mtime, size) VALUES(?,?,?)",
        (rel, st.st_mtime, st.st_size))
    return True


# --------------------------------------------------------------------------
# Markdown rendering: the workbook page
# --------------------------------------------------------------------------
#
# A page holds two kinds of content.
#
#   * Boxes (Obsidian callouts) and headings come from the Kobo. They are
#     rebuilt on every run.
#   * The lines between "%% yours: <chapter> %%" and the next "%% end %%",
#     right under each chapter heading, belong to the reader. They are read
#     back from the file before every rebuild and written out again exactly
#     as found. This program never edits them; it only puts a prompt there
#     when it first makes the space. The space has no label: the prompt, and
#     then the reader's own plain text among the boxes, shows what it is.
#
# The reader's text is also kept in the database (`yours`), so a deleted or
# damaged page gets it back, and every version of a page this program did not
# write is kept in `page_history`. A page the reader changed in the last few
# minutes is left alone until it is quiet (QUIET_SECONDS).

# A note that is only ".h1", ".h2" or ".h3": a Readwise habit for marking where
# a quote sat in the book. The chapter heading says that now, so the note is
# kept in the database and left off the page.
_HEADING_NOTE = re.compile(r"\s*\.h[1-6]\s*$", re.IGNORECASE)

PROMPT_CHAPTER = ("*Write what this chapter said, from memory. "
                  "Then open the highlights and compare.*")
PROMPT_BOOK = ("*When you finish: what is the book about, is it true, "
               "and what will you do with it?*")
BOOK_KEY = "(the book as a whole)"

_YOURS_START = re.compile(r"^%% yours: (.+?) %%\s*$")
_YOURS_END = re.compile(r"^%% end %%\s*$")
# Where a reader's space ends when its "%% end %%" line has been deleted.
_FALLBACK_END = re.compile(r"^(> \[!quote\][-+] \d+ highlights?\b|## )")

# What a highlight's colour on the Kobo means. Any other colour is a plain
# highlight.
KINDS = {"orange": "question", "green": "act"}
KIND_CALLOUT = {"question": "> > [!question] Question",
                "act": "> > [!success] Act on it"}
HISTORY_KEPT = 200  # versions of one page kept in page_history
# A page that someone else changed this recently is being worked on. Rebuilding
# it now would race the reader's own saves: Obsidian on their device and this
# program would each keep replacing the other's version. Wait until it is quiet.
QUIET_SECONDS = 300


def _yaml_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _sanitize_filename(name):
    name = re.sub(r'[/\\:*?"<>|\x00-\x1f]', " ", name)
    name = re.sub(r"\s+", " ", name).strip().strip(".")
    return name[:120] or "Untitled"


def _chapter_key(chapter):
    """The name a chapter's space is filed under."""
    return re.sub(r"\s+", " ", chapter.replace("%", "")).strip() or "Highlights"


def _count(n, word):
    return f"{n} {word}" if n == 1 else f"{n} {word}s"


def _nice_date(stamp):
    """'2026-12-07 19:03:53' -> '7 Dec 2026'."""
    try:
        d = datetime.strptime(stamp[:10], "%Y-%m-%d")
    except ValueError:
        return stamp[:10]
    return f"{d.day} {d.strftime('%b %Y')}"


def _md(line):
    """One line of book text, made safe to sit inside a Markdown quote."""
    line = line.replace("%%", "% %").replace("<", "\\<")
    if re.match(r"\s*([#>+*-]|\d+[.)])(\s|$)", line):
        line = "\\" + line.lstrip()
    return line


def _one_line(text):
    return _md(" ".join(text.split()))


def is_written(raw):
    """True when a reader's space holds more than blank lines or our prompt."""
    lines = [l.strip() for l in raw.splitlines() if l.strip()]
    return any(l not in (PROMPT_CHAPTER, PROMPT_BOOK) for l in lines)


def parse_yours(text):
    """The reader's spaces in a page: {chapter key: the exact text inside}."""
    lines = text.split("\n")
    starts = [(i, m.group(1).strip()) for i, l in enumerate(lines)
              for m in [_YOURS_START.match(l)] if m]
    regions = {}
    for n, (i, key) in enumerate(starts):
        limit = starts[n + 1][0] if n + 1 < len(starts) else len(lines)
        end = next((j for j in range(i + 1, limit)
                    if _YOURS_END.match(lines[j])), None)
        if end is None:
            # The end line is gone. Stop at the first thing we wrote after it.
            end = next((j for j in range(i + 1, limit)
                        if _FALLBACK_END.match(lines[j])), limit)
            body = lines[i + 1:end]
            while body and not body[-1].strip():
                body.pop()
            body.append("")
        else:
            body = lines[i + 1:end]
        regions.setdefault(key, "\n".join(body))
    return regions


def sync_yours(con, page, existing, now):
    """Bring the database's copy of the reader's text in step with the page.

    Returns {key: (text, when it last changed)}. A space that is missing from
    the page keeps its stored text, so a deleted page gets it back. A space
    that is on the page wins, even when it is empty.
    """
    stored = {r["key"]: (r["text"], r["changed"]) for r in con.execute(
        "SELECT key, text, changed FROM yours WHERE page=?", (page,))}
    if existing is None:
        return stored
    for key, text in parse_yours(existing).items():
        if key in stored and stored[key][0] == text:
            continue
        if key in stored and is_written(stored[key][0]):
            con.execute(
                "INSERT INTO yours_history(page, key, text, replaced) "
                "VALUES(?,?,?,?)", (page, key, stored[key][0], now))
        con.execute(
            """INSERT INTO yours(page, key, text, changed) VALUES(?,?,?,?)
               ON CONFLICT(page, key) DO UPDATE SET
                 text=excluded.text, changed=excluded.changed""",
            (page, key, text, now))
        stored[key] = (text, now)
    return stored


def _yours_block(key, yours, prompt):
    raw = yours[key][0] if key in yours else f"\n{prompt}\n"
    return [f"%% yours: {key} %%"] + raw.split("\n") + ["%% end %%"]


def _highlight_lines(h, is_new):
    """One highlight as lines inside the chapter's box."""
    kind = KINDS.get(h["color"])
    out = [KIND_CALLOUT[kind]] if kind else []
    text = [_md(l) for l in h["text"].splitlines()] or [""]
    tail = []
    if h["page"] is not None:
        tail.append(f"<small>p.\u00a0{int(h['page'])}</small>")
    if is_new:
        tail.append("==new==")
    if tail:
        text[-1] = (text[-1] + " " + " ".join(tail)).strip()
    out += [f"> > {l}".rstrip() for l in text]
    note = "" if _HEADING_NOTE.match(h["note"]) else h["note"].strip()
    if note:
        out.append("> >")
        out += [f"> > *{_md(l)}*" if l.strip() and "*" not in l
                else f"> > {_md(l)}".rstrip() for l in note.splitlines()]
    return out


def _pages(highlights):
    nums = sorted(int(h["page"]) for h in highlights if h["page"] is not None)
    if not nums:
        return ""
    return f"page {nums[0]}" if nums[0] == nums[-1] else \
        f"pages {nums[0]} to {nums[-1]}"


def render_page(book, highlights, yours, today):
    title = book["title"]
    authors = [a.strip() for a in re.split(r"[\n;]", book["authors"]) if a.strip()]
    last = max((h["datetime"] for h in highlights if h["datetime"]), default="")

    chapters = {}  # key -> (name, highlights), in book order
    for h in highlights:
        name = h["chapter"].strip() or "Highlights"
        chapters.setdefault(_chapter_key(name), (name, []))[1].append(h)

    byline = [", ".join(authors)] if authors else []
    byline.append(_count(len(highlights), "highlight"))
    if last:
        byline.append("last read " + _nice_date(last))
    # Properties first: Obsidian shows them as a block at the top of the page,
    # and they are what a query over the vault can sort and filter by.
    lines = ["---", f"title: {_yaml_str(title)}"]
    if authors:
        lines += ["authors:"] + [f"  - {_yaml_str(a)}" for a in authors]
    lines.append(f"highlights: {len(highlights)}")
    if last:
        lines.append(f"last_highlight: {_yaml_str(last)}")
    lines += ["tags: [kobo-highlights]", "---", "",
              f"# {title}", "", " · ".join(byline)]

    # Every question and every action in the book, gathered at the top.
    for kind, callout, heading in (("question", "question", "Open questions"),
                                   ("act", "success", "To act on")):
        found = [(name, h) for name, hs in chapters.values() for h in hs
                 if KINDS.get(h["color"]) == kind]
        if not found:
            continue
        lines += ["", f"> [!{callout}] {heading} · {len(found)}"]
        for name, h in found:
            where = name + (f", p.\u00a0{int(h['page'])}" if h["page"] is not None else "")
            lines.append(f"> - {_one_line(h['text'])} <small>{_md(where)}</small>")

    if len(chapters) > 1:
        done = sum(1 for k in chapters if k in yours and is_written(yours[k][0]))
        fold = "-" if len(chapters) > 8 else ""
        lines += ["", f"> [!abstract]{fold} Chapters · {done} of {len(chapters)} "
                      "written"]
        for key, (name, hs) in chapters.items():
            state = "written" if key in yours and is_written(yours[key][0]) \
                else "not written yet"
            lines.append(f"> - {_md(name)} · {_count(len(hs), 'highlight')} · {state}")

    for key, (name, hs) in chapters.items():
        written = key in yours and is_written(yours[key][0])
        since = yours[key][1] if written else None
        new = [h for h in hs if since and h["datetime"] > since]
        bits = [_count(len(hs), "highlight")]
        for kind, one in (("question", "question"), ("act", "to act on")):
            n = sum(1 for h in hs if KINDS.get(h["color"]) == kind)
            if n:
                bits.append(f"{n} {one}" if kind == "act" else _count(n, one))
        if _pages(hs):
            bits.append(_pages(hs))
        if new:
            bits.append(f"{len(new)} new since your summary")
        elif not written and any(h["datetime"][:10] == today for h in hs):
            # A chapter the reader has already written up is not news.
            bits.append("new today")
        lines += ["", f"## {_md(name)}", ""]
        lines += _yours_block(key, yours, PROMPT_CHAPTER)
        lines += ["", f"> [!quote]{'+' if new else '-'} " + " · ".join(bits)]
        for i, h in enumerate(hs):
            if i:
                lines.append(">")
            lines += _highlight_lines(h, h in new)

    lines += ["", "## The book as a whole", ""]
    lines += _yours_block(BOOK_KEY, yours, PROMPT_BOOK)

    # Text the reader wrote for a chapter that has no highlights any more.
    orphans = [k for k in yours if k != BOOK_KEY and k not in chapters
               and is_written(yours[k][0])]
    if orphans:
        lines += ["", "## Kept from earlier"]
        for key in sorted(orphans):
            lines += ["", f"###### {key}"] + _yours_block(key, yours, "")
    lines.append("")
    return "\n".join(lines)


def page_highlights(con, copies):
    """Every highlight of one book, across all the copies it was read in.

    A copy is one row in `books`: the same title read from a different file
    (the old hand-copied EPUB, then the Library's cleaned one) has a different
    content hash. Copies are taken oldest first, each in book order, and a
    passage highlighted in two copies is kept once, the one with a note winning.
    """
    seen, out = {}, []
    for b in copies:
        for r in con.execute(
                "SELECT * FROM highlights WHERE book_id=? ORDER BY ord, datetime",
                (b["id"],)):
            h = dict(r)
            if h["text"] in seen:
                kept = seen[h["text"]]
                if h["note"] and not kept["note"]:
                    kept["note"] = h["note"]
                continue
            seen[h["text"]] = h
            out.append(h)
    return out


def _sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _keep_version(con, name, existing, now):
    """Keep a copy of a page as found, unless it is the one we last wrote."""
    row = con.execute("SELECT sha FROM pages WHERE name=?", (name,)).fetchone()
    sha = _sha(existing)
    if row and row["sha"] == sha:
        return
    con.execute("INSERT OR IGNORE INTO page_history(name, sha, content, seen) "
                "VALUES(?,?,?,?)", (name, sha, existing, now))
    con.execute(
        """DELETE FROM page_history WHERE name=? AND sha NOT IN (
             SELECT sha FROM page_history WHERE name=?
             ORDER BY seen DESC, rowid DESC LIMIT ?)""",
        (name, name, HISTORY_KEPT))


def _being_edited(con, name, existing, path, now):
    """True when the page holds a change we did not make, made moments ago."""
    row = con.execute("SELECT sha FROM pages WHERE name=?", (name,)).fetchone()
    if row and row["sha"] == _sha(existing):
        return False
    age = now.timestamp() - path.stat().st_mtime
    return 0 <= age < QUIET_SECONDS


def render_all(con, out_dir, now=None):
    now = now or datetime.now()
    stamp, today = now.strftime("%Y-%m-%d %H:%M:%S"), now.strftime("%Y-%m-%d")
    books = [dict(r) for r in con.execute(
        "SELECT * FROM books ORDER BY title, id")]
    # One page per title and first author, whichever copy was read.
    pages = {}
    for b in books:
        base = b["title"] + (" - " + b["authors"].splitlines()[0]
                             if b["authors"] else "")
        pages.setdefault(_sanitize_filename(base), []).append(b)

    written = 0
    for name, copies in pages.items():
        highlights = page_highlights(con, copies)
        if not highlights:
            continue
        path = out_dir / f"{name}.md"
        try:
            existing = path.read_text(encoding="utf-8") if path.exists() else None
        except (OSError, UnicodeError) as e:
            print(f"ERROR reading {path}, page left alone: {e}", file=sys.stderr)
            continue
        with con:
            if existing is not None:
                _keep_version(con, name, existing, stamp)
            yours = sync_yours(con, name, existing, stamp)
            if existing is not None and _being_edited(con, name, existing, path, now):
                continue
            content = render_page(copies[0], highlights, yours, today)
            if content == existing:
                continue
            # Obsidian's sync client may have changed the page since we read
            # it. If so, leave it: the next run starts from the new version.
            if existing is not None and (not path.exists() or
                                         path.read_text(encoding="utf-8") != existing):
                continue
            tmp = path.with_name(f".{path.name}.tmp")
            tmp.write_text(content, encoding="utf-8")
            os.replace(tmp, path)
            con.execute(
                """INSERT INTO pages(name, sha) VALUES(?,?)
                   ON CONFLICT(name) DO UPDATE SET sha=excluded.sha""",
                (name, _sha(content)))
            written += 1
    return written


# --------------------------------------------------------------------------


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--shelf", required=True, type=Path, action="append",
                    help="folder holding .sdr sidecars, in any layout; "
                         "repeat for several folders")
    ap.add_argument("--db", required=True, type=Path,
                    help="SQLite database path")
    ap.add_argument("--out", required=True, type=Path,
                    help="Markdown output directory")
    args = ap.parse_args()

    args.out.mkdir(parents=True, exist_ok=True)
    con = sqlite3.connect(args.db)
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA foreign_keys=ON")
    con.executescript(SCHEMA)

    # Folders are read in the order given. A book is keyed by its content hash,
    # so when two folders both hold a changed sidecar for it, the later wins.
    sidecars = [(p, shelf) for shelf in args.shelf if shelf.is_dir()
                for p in sorted(shelf.rglob("*.sdr/metadata.*.lua"))]
    parsed = errors = 0
    for lua_path, shelf in sidecars:
        try:
            with con:
                if ingest_sidecar(con, lua_path, shelf):
                    parsed += 1
        except (LuaParseError, OSError, UnicodeError) as e:
            errors += 1
            print(f"ERROR {lua_path}: {e}", file=sys.stderr)

    written = render_all(con, args.out)
    con.close()
    print(f"sidecars: {len(sidecars)} scanned, {parsed} (re)parsed, "
          f"{errors} errors; markdown: {written} written")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
