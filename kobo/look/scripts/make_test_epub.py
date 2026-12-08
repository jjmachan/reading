"""Small EPUB builder for the emulator.

    python scripts/make_test_epub.py out/Walden.epub

builds a Walden test book (public-domain excerpts from Thoreau's Walden, 1854)
with four chapters; `build_epub` is reused by make_demo_library.py.
"""
import io
import os
import sys
import zipfile

from PIL import Image, ImageDraw, ImageFont

FONTS = os.path.join(os.path.dirname(__file__), "..", "fonts")

ECONOMY = [
    "When I wrote the following pages, or rather the bulk of them, I lived alone, in the woods, "
    "a mile from any neighbor, in a house which I had built myself, on the shore of Walden Pond, "
    "in Concord, Massachusetts, and earned my living by the labor of my hands only. I lived there "
    "two years and two months. At present I am a sojourner in civilized life again.",
    "The mass of men lead lives of quiet desperation. What is called resignation is confirmed desperation.",
]
WHERE_I_LIVED = [
    "At a certain season of our life we are accustomed to consider every spot as the possible site of "
    "a house. I have thus surveyed the country on every side within a dozen miles of where I live. In "
    "imagination I have bought all the farms in succession, for all were to be bought, and I knew their "
    "price. I walked over each farmer’s premises, tasted his wild apples, discoursed on husbandry with "
    "him, took his farm at his price, at any price, mortgaging it to him in my mind; even put a higher "
    "price on it,—took everything but a deed of it,—took his word for his deed, for I dearly love "
    "to talk,—cultivated it, and him too to some extent, I trust, and withdrew when I had enjoyed it "
    "long enough, leaving him to carry it on.",
    "This experience entitled me to be regarded as a sort of real-estate broker by my friends. Wherever "
    "I sat, there I might live, and the landscape radiated from me accordingly.",
    "I went to the woods because I wished to live deliberately, to front only the essential facts of "
    "life, and see if I could not learn what it had to teach, and not, when I came to die, discover "
    "that I had not lived. I did not wish to live what was not life, living is so dear; nor did I wish "
    "to practise resignation, unless it was quite necessary. I wanted to live deep and suck out all the "
    "marrow of life, to live so sturdily and Spartan-like as to put to rout all that was not life, to "
    "cut a broad swath and shave close, to drive life into a corner, and reduce it to its lowest terms.",
    "Still we live meanly, like ants; though the fable tells us that we were long ago changed into men; "
    "like pygmies we fight with cranes; it is error upon error, and clout upon clout, and our best "
    "virtue has for its occasion a superfluous and evitable wretchedness. Our life is frittered away by "
    "detail. An honest man has hardly need to count more than his ten fingers, or in extreme cases he "
    "may add his ten toes, and lump the rest. Simplicity, simplicity, simplicity!",
    "Simplify, simplify. Instead of three meals a day, if it be necessary eat but one; instead of a "
    "hundred dishes, five; and reduce other things in proportion.",
]
SOLITUDE = [
    "This is a delicious evening, when the whole body is one sense, and imbibes delight through every "
    "pore. I go and come with a strange liberty in Nature, a part of herself.",
]

# (title, paragraphs, times repeated) -- repeats only pad chapters that are never shown
WALDEN = [
    ("Economy", ECONOMY, 100),
    ("Where I Lived, and What I Lived For", WHERE_I_LIVED, 18),
    ("Reading", ECONOMY, 60),
    ("Solitude", SOLITUDE, 180),
]


def typographic_cover(title, author, bg, fg, style="serif"):
    """A plain 600x900 cover: title and author set in Literata or Inter Tight."""
    img = Image.new("RGB", (600, 900), bg)
    d = ImageDraw.Draw(img)
    if style == "swiss":
        big = ImageFont.truetype(os.path.join(FONTS, "intertight", "InterTight-ExtraBold.ttf"), 78)
        small = ImageFont.truetype(os.path.join(FONTS, "intertight", "InterTight-Medium.ttf"), 30)
        d.rectangle((48, 60, 160, 72), fill=fg)
        y = 110
        for line in wrap(d, title, big, 500):
            d.text((48, y), line, font=big, fill=fg)
            y += 86
        d.text((48, 820), author, font=small, fill=fg, anchor="ls")
    else:
        big = ImageFont.truetype(os.path.join(FONTS, "literata", "Literata-Bold.ttf"), 72)
        small = ImageFont.truetype(os.path.join(FONTS, "literata", "Literata-Italic.ttf"), 34)
        lines = wrap(d, title, big, 480)
        y = 420 - (len(lines) - 1) * 44
        for line in lines:
            d.text((300, y), line, font=big, fill=fg, anchor="mm")
            y += 88
        d.text((300, y + 20), author, font=small, fill=fg, anchor="mm")
        d.line((260, 150, 340, 150), fill=fg, width=3)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=88)
    return buf.getvalue()


def wrap(draw, text, font, width):
    lines, line = [], ""
    for word in text.split():
        test = f"{line} {word}".strip()
        if draw.textlength(test, font=font) <= width or not line:
            line = test
        else:
            lines.append(line)
            line = word
    return lines + [line]


def build_epub(out, title, author, chapters, cover_jpeg, uid):
    """chapters: list of (chapter title, [paragraphs], repeat)."""
    with zipfile.ZipFile(out, "w") as z:
        z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml",
                   '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                   '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        z.writestr("OEBPS/cover.jpg", cover_jpeg)
        manifest = ['<item id="cover" href="cover.jpg" media-type="image/jpeg"/>']
        spine, nav = [], []
        for i, (ch_title, paras, repeat) in enumerate(chapters, 1):
            body = "".join(f"<p>{p}</p>" for _ in range(repeat) for p in paras)
            z.writestr(f"OEBPS/ch{i}.xhtml",
                       f'<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>{ch_title}</title></head>'
                       f"<body><h1>{ch_title}</h1>{body}</body></html>")
            manifest.append(f'<item id="ch{i}" href="ch{i}.xhtml" media-type="application/xhtml+xml"/>')
            spine.append(f'<itemref idref="ch{i}"/>')
            nav.append(f'<navPoint id="n{i}" playOrder="{i}"><navLabel><text>{ch_title}</text></navLabel><content src="ch{i}.xhtml"/></navPoint>')
        z.writestr("OEBPS/toc.ncx",
                   '<?xml version="1.0" encoding="utf-8"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
                   f'<head><meta name="dtb:uid" content="{uid}"/></head><docTitle><text>{title}</text></docTitle>'
                   f'<navMap>{"".join(nav)}</navMap></ncx>')
        z.writestr("OEBPS/content.opf",
                   '<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">'
                   f'<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:creator>{author}</dc:creator>'
                   f'<dc:language>en</dc:language><dc:identifier id="uid">{uid}</dc:identifier><meta name="cover" content="cover"/></metadata>'
                   f'<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{"".join(manifest)}</manifest>'
                   f'<spine toc="ncx">{"".join(spine)}</spine></package>')


def build_walden(out):
    cover = typographic_cover("Walden", "Henry David Thoreau", (38, 70, 58), (240, 232, 210))
    build_epub(out, "Walden", "Henry David Thoreau", WALDEN, cover, "walden-test")


if __name__ == "__main__":
    build_walden(sys.argv[1] if len(sys.argv) > 1 else "walden-test.epub")
