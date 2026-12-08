"""Put emulator screenshots into a simple e-reader frame for the README.

    python scripts/frame_screens.py emulator/out docs/screens

Takes readme-library.png, readme-reading.png and readme-sleep.png and writes
library.png, reading.png and sleep.png with a white bezel, rounded corners and
a soft shadow on a transparent background (reads well in light and dark mode).
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

SHOTS = {"readme-library.png": "library.png", "readme-reading.png": "reading.png",
         "readme-sleep.png": "sleep.png"}
SCREEN_W = 720          # screen width in the output, px
BEZEL = (44, 44, 44, 92)  # left, top, right, bottom
RADIUS = 46
SHADOW = 28


def frame(src, dst):
    screen = Image.open(src).convert("RGB")
    screen = screen.resize((SCREEN_W, round(screen.height * SCREEN_W / screen.width)), Image.LANCZOS)
    body_w = screen.width + BEZEL[0] + BEZEL[2]
    body_h = screen.height + BEZEL[1] + BEZEL[3]
    pad = SHADOW * 2
    canvas = Image.new("RGBA", (body_w + 2 * pad, body_h + 2 * pad), (0, 0, 0, 0))

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (pad, pad + 10, pad + body_w, pad + body_h + 10), RADIUS, fill=(0, 0, 0, 70))
    canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(SHADOW / 2)))

    d = ImageDraw.Draw(canvas)
    d.rounded_rectangle((pad, pad, pad + body_w, pad + body_h), RADIUS,
                        fill=(246, 246, 243, 255), outline=(214, 214, 209, 255), width=2)
    sx, sy = pad + BEZEL[0], pad + BEZEL[1]
    d.rectangle((sx - 2, sy - 2, sx + screen.width + 1, sy + screen.height + 1), fill=(200, 200, 196, 255))
    canvas.paste(screen, (sx, sy))
    canvas.save(dst, optimize=True)
    print(dst)


def main(src_dir, out_dir):
    os.makedirs(out_dir, exist_ok=True)
    for src, dst in SHOTS.items():
        frame(os.path.join(src_dir, src), os.path.join(out_dir, dst))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
