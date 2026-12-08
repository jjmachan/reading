"""Build a demo library of public-domain classics for README screenshots.

    python scripts/make_demo_library.py <books dir>

Each book gets a generated cover and a reading-progress file (.sdr) so the
library grid shows a mix of unread, in-progress and finished books.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from make_test_epub import build_epub, build_walden, typographic_cover  # noqa: E402

FILLER = [("Chapter One", ["A public-domain demo book for the emulator."], 40)]

# title, author, cover background, cover ink, cover style, progress (None = unopened)
BOOKS = [
    ("Meditations", "Marcus Aurelius", (196, 60, 44), (250, 240, 228), "swiss", 0.64),
    ("Pride and Prejudice", "Jane Austen", (232, 222, 204), (60, 44, 40), "serif", 1.0),
    ("Moby-Dick", "Herman Melville", (24, 48, 84), (236, 228, 210), "serif", 0.12),
    ("The Art of War", "Sun Tzu", (20, 20, 20), (236, 200, 90), "swiss", 0.88),
    ("Frankenstein", "Mary Shelley", (70, 84, 72), (230, 236, 222), "serif", None),
    ("The Odyssey", "Homer", (214, 120, 52), (32, 28, 26), "swiss", 0.47),
    ("Middlemarch", "George Eliot", (120, 64, 88), (246, 232, 236), "serif", 0.22),
    ("Leaves of Grass", "Walt Whitman", (210, 220, 168), (40, 60, 30), "swiss", 0.05),
    ("Dracula", "Bram Stoker", (90, 14, 20), (236, 220, 214), "serif", 0.73),
    ("The Republic", "Plato", (238, 236, 230), (28, 28, 28), "swiss", 0.15),
    ("Little Women", "Louisa May Alcott", (176, 196, 214), (34, 48, 70), "serif", None),
]


def sdr(books_dir, filename, progress):
    folder = os.path.join(books_dir, filename[: -len(".epub")] + ".sdr")
    os.makedirs(folder, exist_ok=True)
    status = "complete" if progress >= 1 else "reading"
    with open(os.path.join(folder, "metadata.epub.lua"), "w") as f:
        f.write("return {\n"
                f'    ["percent_finished"] = {progress},\n'
                f'    ["summary"] = {{ ["status"] = "{status}" }},\n'
                "}\n")


def main(books_dir):
    os.makedirs(books_dir, exist_ok=True)
    build_walden(os.path.join(books_dir, "Walden.epub"))
    for title, author, bg, fg, style, progress in BOOKS:
        filename = title.replace(" ", "_") + ".epub"
        cover = typographic_cover(title, author, bg, fg, style)
        build_epub(os.path.join(books_dir, filename), title, author, FILLER, cover, filename)
        if progress is not None:
            sdr(books_dir, filename, progress)
    print(f"demo library: {len(BOOKS) + 1} books in {books_dir}")


if __name__ == "__main__":
    main(sys.argv[1])
