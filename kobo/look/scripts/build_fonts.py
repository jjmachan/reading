"""Build the static font instances in fonts/ from Google Fonts' variable fonts.

    nix develop --command python scripts/build_fonts.py

KOReader picks weights from separate files, so each weight becomes its own TTF.
Names are rewritten so the reading font shows up as plain "Literata" with
Regular / Bold / Italic / Bold Italic styles.
"""
import os
import urllib.request

from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ROOT = os.path.join(os.path.dirname(__file__), "..")
SRC = "https://raw.githubusercontent.com/google/fonts/main/ofl/"
CACHE = os.path.join(ROOT, "emulator", ".cache", "fonts")


def fetch(path):
    os.makedirs(CACHE, exist_ok=True)
    local = os.path.join(CACHE, os.path.basename(path))
    if not os.path.exists(local):
        urllib.request.urlretrieve(SRC + path, local)
    return local


def set_names(font, family, style, ps_name, weight, bold=False, italic=False):
    name = font["name"]
    for rec in list(name.names):
        if rec.nameID in (1, 2, 3, 4, 6, 16, 17, 21, 22, 25):
            name.removeNames(nameID=rec.nameID)
    basic = style in ("Regular", "Bold", "Italic", "Bold Italic")
    family1 = family if basic else f"{family} {style}"
    style2 = style if basic else ("Italic" if italic else "Regular")
    full = family if style == "Regular" else f"{family} {style}"
    for name_id, value in ((1, family1), (2, style2), (3, f"{ps_name};static"), (4, full),
                           (6, ps_name), (16, family), (17, style)):
        name.setName(value, name_id, 3, 1, 0x409)
    os2 = font["OS/2"]
    os2.usWeightClass = weight
    sel = (1 if italic else 0) | (32 if bold else 0) | (64 if not (italic or bold) else 0)
    os2.fsSelection = (os2.fsSelection & ~(1 | 32 | 64)) | sel
    font["head"].macStyle = (2 if italic else 0) | (1 if bold else 0)
    if "STAT" in font:
        del font["STAT"]


def make(src, axes, out, family, style, ps_name, weight, bold=False, italic=False):
    font = instantiateVariableFont(TTFont(src), axes)
    set_names(font, family, style, ps_name, weight, bold, italic)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    font.save(out)
    print(os.path.relpath(out, ROOT))


def main():
    inter = fetch("intertight/InterTight%5Bwght%5D.ttf")
    for weight, style in ((400, "Regular"), (500, "Medium"), (600, "SemiBold"),
                          (700, "Bold"), (800, "ExtraBold")):
        make(inter, {"wght": weight}, f"{ROOT}/fonts/intertight/InterTight-{style}.ttf",
             "Inter Tight", style, f"InterTight-{style}", weight, bold=weight == 700)

    upright = fetch("literata/Literata%5Bopsz,wght%5D.ttf")
    italic = fetch("literata/Literata-Italic%5Bopsz,wght%5D.ttf")
    for src, weight, style, is_italic in ((upright, 400, "Regular", False), (upright, 700, "Bold", False),
                                          (italic, 400, "Italic", True), (italic, 700, "Bold Italic", True)):
        file_style = style.replace(" ", "")
        make(src, {"wght": weight, "opsz": 12}, f"{ROOT}/fonts/literata/Literata-{file_style}.ttf",
             "Literata", style, f"Literata-{file_style}", weight, bold=weight == 700, italic=is_italic)


if __name__ == "__main__":
    main()
