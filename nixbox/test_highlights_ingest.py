"""Tests for the workbook page that highlights-ingest.py writes.

Run from the repo root:

    uv run python hosts/nixbox/media/test_highlights_ingest.py

Most of these guard one promise: text the reader types into a page is never
lost or altered by a rebuild.
"""

import importlib.util
import os
import sqlite3
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

_spec = importlib.util.spec_from_file_location(
    "ingest", Path(__file__).with_name("highlights-ingest.py"))
ingest = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ingest)

CH1, CH2 = "The Psychology of Daily Routine", "10 Things"
PAGE = "A Book - An Author"


class Workbook(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.out = Path(self.dir.name)
        self.con = sqlite3.connect(":memory:")
        self.con.row_factory = sqlite3.Row
        self.con.executescript(ingest.SCHEMA)
        self.con.execute("INSERT INTO books(id, key, title, authors, sdr_path, md5) "
                         "VALUES(1, 'k1', 'A Book', 'An Author', 'x', 'k1')")
        self.ord = 0
        self.add(CH1, "First point.", page=15)
        self.add(CH1, "Second point.", page=16)
        self.add(CH2, "Third point.", page=21)
        self.path = self.out / f"{PAGE}.md"

    def tearDown(self):
        self.dir.cleanup()

    def add(self, chapter, text, page=None, when="2026-12-07 19:00:00",
            color="yellow", note="", book=1):
        self.ord += 1
        self.con.execute(
            "INSERT INTO highlights(book_id, datetime, ord, page, chapter, text, "
            "note, color) VALUES(?,?,?,?,?,?,?,?)",
            (book, when, self.ord, page, chapter, text, note, color))

    def render(self, when="2026-12-08 09:00:00"):
        return ingest.render_all(self.con, self.out,
                                 now=datetime.strptime(when, "%Y-%m-%d %H:%M:%S"))

    def page(self):
        return self.path.read_text(encoding="utf-8")

    def write_in(self, key, text):
        """Replace the prompt in one space, as the reader would in Obsidian."""
        lines, out, inside = self.page().split("\n"), [], False
        for line in lines:
            if line == f"%% yours: {key} %%":
                out += [line, ""] + text.split("\n") + [""]
                inside = True
            elif inside and line == "%% end %%":
                inside = False
                out.append(line)
            elif not inside:
                out.append(line)
        self.path.write_text("\n".join(out), encoding="utf-8")

    # ---- the page itself ----

    def test_first_render(self):
        self.assertEqual(self.render(), 1)
        page = self.page()
        self.assertTrue(page.startswith(
            '---\ntitle: "A Book"\nauthors:\n  - "An Author"\nhighlights: 3\n'
            'last_highlight: "2026-12-07 19:00:00"\ntags: [kobo-highlights]\n---\n\n'
            "# A Book\n\nAn Author · 3 highlights · last read 7 Dec 2026\n"))
        self.assertIn(f"## {CH1}\n\n%% yours: {CH1} %%\n\n"
                      f"{ingest.PROMPT_CHAPTER}\n\n%% end %%", page)
        self.assertNotIn("In your words", page)
        self.assertIn("> [!quote]- 2 highlights · pages 15 to 16", page)
        self.assertIn("> [!quote]- 1 highlight · page 21", page)
        self.assertIn("> > First point. <small>p.\u00a015</small>", page)
        self.assertIn(f"%% yours: {ingest.BOOK_KEY} %%", page)
        self.assertIn("> [!abstract] Chapters · 0 of 2 written\n"
                      f"> - {CH1} · 2 highlights · not written yet", page)
        self.assertNotIn("Open questions", page)

    def test_second_run_writes_nothing(self):
        self.render()
        self.assertEqual(self.render(), 0)

    def test_read_today_is_marked(self):
        self.render(when="2026-12-07 19:05:00")
        self.assertIn("pages 15 to 16 · new today", self.page())
        self.render(when="2026-12-08 00:01:00")
        self.assertNotIn("new today", self.page())

    def test_written_chapter_is_not_marked_new_today(self):
        self.render(when="2026-12-07 19:05:00")
        self.write_in(CH1, "My summary.")
        old = datetime(2026, 12, 7, 19, 6, 0).timestamp()
        os.utime(self.path, (old, old))
        self.render(when="2026-12-07 19:30:00")
        page = self.page()
        self.assertIn("> [!quote]- 2 highlights · pages 15 to 16\n", page)
        self.assertIn("> [!quote]- 1 highlight · page 21 · new today", page)

    def test_colours(self):
        self.add(CH1, "Is this so?", page=17, color="orange")
        self.add(CH1, "Do this.", page=18, color="green")
        self.render()
        page = self.page()
        self.assertIn("> > [!question] Question\n> > Is this so? <small>p.\u00a017</small>", page)
        self.assertIn("> > [!success] Act on it\n> > Do this. <small>p.\u00a018</small>", page)
        self.assertIn("> [!question] Open questions · 1\n> - Is this so? "
                      f"<small>{CH1}, p.\u00a017</small>", page)
        self.assertIn("> [!success] To act on · 1", page)
        self.assertIn("4 highlights · 1 question · 1 to act on · pages 15 to 18", page)

    def test_notes_and_heading_notes(self):
        self.add(CH2, "With a note.", page=22, note="my thought")
        self.add(CH2, "Old habit.", page=23, note=".h1")
        self.render()
        page = self.page()
        self.assertIn("> > With a note. <small>p.\u00a022</small>\n> >\n> > *my thought*", page)
        self.assertNotIn(".h1", page)

    def test_book_text_cannot_break_the_page(self):
        self.add(CH2, "# not a heading\n%% yours: fake %%\n<b>bold</b>", page=24)
        self.render()
        page = self.page()
        self.assertIn("> > \\# not a heading\n> > % % yours: fake % %\n> > \\<b>bold\\</b>", page)
        self.assertNotIn("fake", ingest.parse_yours(page))

    def test_one_page_for_two_copies(self):
        self.con.execute("INSERT INTO books(id, key, title, authors, sdr_path, md5) "
                         "VALUES(2, 'k2', 'A Book', 'An Author', 'y', 'k2')")
        self.add(CH1, "First point.", page=3, book=2)   # same passage again
        self.add(CH1, "From the new copy.", page=4, book=2)
        self.assertEqual(self.render(), 1)
        self.assertEqual(len(list(self.out.glob("*.md"))), 1)
        page = self.page()
        self.assertEqual(page.count("First point."), 1)
        self.assertEqual(page.count(f"## {CH1}"), 1)
        self.assertIn("From the new copy.", page)

    # ---- the reader's text ----

    def test_page_being_edited_is_left_alone(self):
        self.render(when="2026-12-08 09:00:00")
        self.write_in(CH1, "Half a sent")
        typed = datetime(2026, 12, 8, 9, 10, 0).timestamp()
        os.utime(self.path, (typed, typed))
        self.add(CH1, "Arrived meanwhile.", page=20)
        before = self.page()
        self.assertEqual(self.render(when="2026-12-08 09:11:00"), 0)
        self.assertEqual(self.page(), before)             # not touched
        kept = self.con.execute("SELECT text FROM yours WHERE key=?", (CH1,)).fetchone()
        self.assertIn("Half a sent", kept["text"])        # but already recorded
        self.assertEqual(self.render(when="2026-12-08 09:16:00"), 1)
        self.assertIn("Half a sent", self.page())
        self.assertIn("Arrived meanwhile.", self.page())

    def test_reader_text_survives_untouched(self):
        self.render()
        mine = "Routine makes the mind feel safe.\n\n## my own heading\n\n> [!tip] a box of mine\n> text  "
        self.write_in(CH1, mine)
        before = self.page()
        self.assertEqual(self.render(), 1)          # the chapter list changes
        self.assertIn(f"%% yours: {CH1} %%\n\n{mine}\n\n%% end %%", self.page())
        self.assertIn("Chapters · 1 of 2 written", self.page())
        self.assertEqual(self.render(), 0)
        self.assertEqual(ingest.parse_yours(before)[CH1],
                         ingest.parse_yours(self.page())[CH1])

    def test_new_highlight_after_a_summary(self):
        self.render()
        self.write_in(CH1, "My summary.")
        self.render(when="2026-12-08 10:00:00")     # the summary is seen here
        self.add(CH1, "Read later.", page=19, when="2026-12-09 20:00:00")
        self.render(when="2026-12-10 08:00:00")
        page = self.page()
        self.assertIn("\nMy summary.\n", page)
        self.assertIn("> [!quote]+ 3 highlights · pages 15 to 19 · 1 new since your summary", page)
        self.assertIn("> > Read later. <small>p.\u00a019</small> ==new==", page)
        self.assertNotIn("First point. <small>p.\u00a015</small> ==new==", page)

    def test_deleted_end_line(self):
        self.render()
        self.write_in(CH1, "Still mine.")
        self.path.write_text(self.page().replace(
            "Still mine.\n\n%% end %%", "Still mine.\n"), encoding="utf-8")
        self.render()
        self.assertIn(f"%% yours: {CH1} %%\n\nStill mine.\n\n%% end %%\n\n> [!quote]", self.page())

    def test_cleared_space_stays_clear(self):
        self.render()
        self.write_in(CH1, "")
        self.render()
        self.assertNotIn(ingest.PROMPT_CHAPTER + "\n\n%% end %%\n\n> [!quote]- 2", self.page())
        self.assertEqual(self.render(), 0)

    def test_deleted_page_gets_the_text_back(self):
        self.render()
        self.write_in(CH1, "Do not lose me.")
        self.render()
        self.path.unlink()
        self.render()
        self.assertIn("Do not lose me.", self.page())

    def test_chapter_without_highlights_keeps_its_text(self):
        self.render()
        self.write_in(CH2, "About the second chapter.")
        self.render()
        self.con.execute("DELETE FROM highlights WHERE chapter=?", (CH2,))
        self.render()
        page = self.page()
        self.assertNotIn(f"\n## {CH2}\n", page)
        self.assertIn(f"## Kept from earlier\n\n###### {CH2}\n%% yours: {CH2} %%\n\n"
                      "About the second chapter.", page)
        self.assertEqual(self.render(), 0)

    def test_replaced_text_is_kept_in_history(self):
        self.render()
        self.write_in(CH1, "First draft.")
        self.render()
        self.write_in(CH1, "Second draft.")
        self.render()
        old = [r["text"] for r in self.con.execute("SELECT text FROM yours_history")]
        self.assertTrue(any("First draft." in t for t in old))

    def test_page_from_the_labelled_layout_keeps_its_text(self):
        """Pages written before the label was dropped carry it above each space."""
        self.render()
        self.write_in(CH1, "Written under the old label.")
        self.path.write_text(self.page().replace(
            f"%% yours: {CH1} %%", f"###### In your words\n%% yours: {CH1} %%"),
            encoding="utf-8")
        self.render()
        self.assertNotIn("In your words", self.page())
        self.assertIn(f"%% yours: {CH1} %%\n\nWritten under the old label.\n\n%% end %%",
                      self.page())

    def test_old_format_page_is_kept_then_replaced(self):
        self.path.write_text("---\ntitle: old\n---\n\n# A Book\n\nmy stray edit\n",
                             encoding="utf-8")
        self.render()
        self.assertIn("%% yours:", self.page())
        kept = [r["content"] for r in self.con.execute("SELECT content FROM page_history")]
        self.assertTrue(any("my stray edit" in c for c in kept))

    def test_page_changed_while_we_worked_is_left_alone(self):
        self.render()
        self.add(CH1, "Another.", page=20)
        real = Path.read_text
        calls = {"n": 0}

        def read_text(path, *a, **k):
            text = real(path, *a, **k)
            if path == self.path:
                calls["n"] += 1
                if calls["n"] == 2:        # the check just before writing
                    return text + "typed meanwhile\n"
            return text

        Path.read_text = read_text
        try:
            self.assertEqual(self.render(), 0)
        finally:
            Path.read_text = real
        self.assertNotIn("Another.", self.page())
        self.assertEqual(self.render(), 1)


if __name__ == "__main__":
    unittest.main(verbosity=1)
