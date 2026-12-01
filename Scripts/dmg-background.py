#!/usr/bin/env python3
"""Draws the background of the Almanac.dmg window: Support/dmg/background.png and background@2x.png.

    Scripts/dmg-background.py                 # rewrite both PNGs (needs Pillow)
    Scripts/dmg-background.py --out <dir>     # write them somewhere else, e.g. to preview
    Scripts/dmg-background.py --font <file>   # caption font (default: SF Pro, then Inter, then Helvetica)

Scripts/release.sh combines the two PNGs into one multi-resolution TIFF (`tiffutil -cathidpicheck`),
which Finder uses on Retina screens, and Scripts/dmg-settings.py places the icons over the slots
drawn here. Keep WINDOW, APP_SLOT, APPLICATIONS_SLOT and ICON in step with that file.

Why a mid-tone background: Finder draws the icon labels ("Almanac", "Applications") in black in
light mode and white in dark mode, but the background picture is the same in both. A warm
graphite whose luminance sits between the two (about 0.19) gives each label roughly 4.5:1
contrast, so the window reads the same in either appearance. The art itself stays calm: one soft
gradient, a faint light behind each icon slot, a quiet arrow and a small caption in the app
icon's paper colour.
"""

import argparse
import math
import os
import subprocess
import sys

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
except ImportError:
    sys.exit("Pillow is required: python3 -m pip install Pillow")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Support", "dmg")

# Points (1x). Must match Scripts/dmg-settings.py (CONTENT, icon_locations, icon_size).
WINDOW = (660, 400)
APP_SLOT = (165, 180)
APPLICATIONS_SLOT = (495, 180)
ICON = 128
CAPTION = "Drag Almanac to Applications"
CAPTION_Y = 318  # baseline-ish centre of the caption; clear of the bottom edge Finder may crop

# Warm graphite, lighter at the top. The label band (just under the icons) sits at luminance
# ~0.19: black and white text both get about 4.5:1 there.
TOP = (140, 130, 119)
MIDDLE = (128, 118, 108)
BOTTOM = (112, 103, 94)
PAPER = (245, 236, 221)  # the app icon's page colour

FONT_CANDIDATES = [
    "/System/Library/Fonts/SFNS.ttf",
    "/Library/Fonts/Inter.ttc",
    "/Library/Fonts/Inter-VariableFont_opsz,wght.ttf",
    "/usr/share/fonts/truetype/sand-box/google/Inter/Inter-VariableFont_opsz,wght.ttf",
    "/usr/share/fonts/truetype/inter/Inter-VariableFont_opsz,wght.ttf",
    "/System/Library/Fonts/Helvetica.ttc",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
]


def luminance(rgb):
    def channel(c):
        c /= 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    r, g, b = (channel(c) for c in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    la, lb = sorted((luminance(a), luminance(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


def lerp(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def gradient_at(t):
    """Vertical gradient: TOP → MIDDLE at the label band → BOTTOM."""
    band = (APP_SLOT[1] + ICON / 2 + 18) / WINDOW[1]
    if t <= band:
        return lerp(TOP, MIDDLE, t / band)
    return lerp(MIDDLE, BOTTOM, (t - band) / (1 - band))


def load_font(path, size):
    font = ImageFont.truetype(path, size)
    try:
        axes = {axis["name"]: axis for axis in font.get_variation_axes()}
    except (OSError, AttributeError):
        return font
    values = []
    for name, axis in axes.items():
        key = name.decode() if isinstance(name, bytes) else name
        if key.lower() in ("weight", "wght"):
            values.append(max(axis["minimum"], min(axis["maximum"], 500)))
        elif key.lower() in ("optical size", "opsz"):
            values.append(max(axis["minimum"], min(axis["maximum"], size)))
        else:
            values.append(axis["default"])
    font.set_variation_by_axes(values)
    return font


def find_font(explicit):
    if explicit:
        return explicit
    for path in FONT_CANDIDATES:
        if os.path.exists(path):
            return path
    try:
        path = subprocess.run(
            ["fc-match", "-f", "%{file}", "Inter:weight=500"], capture_output=True, text=True, check=True
        ).stdout
        if path:
            return path
    except (OSError, subprocess.CalledProcessError):
        pass
    sys.exit("No caption font found; pass --font <path to a .ttf/.otf>")


def render(scale, font_path):
    """Draws the background at `scale` (1 or 2), supersampled 4x for smooth edges."""
    ss = 4
    k = scale * ss
    w, h = WINDOW[0] * k, WINDOW[1] * k

    # Gradient, one row at a time.
    base = Image.new("RGB", (1, h))
    for y in range(h):
        base.putpixel((0, y), gradient_at(y / (h - 1)))
    img = base.resize((w, h)).convert("RGBA")

    # A faint pool of light behind each icon slot, kept above the label band.
    glow = Image.new("L", (w, h), 0)
    gd = ImageDraw.Draw(glow)
    r = 92 * k
    for cx, cy in (APP_SLOT, APPLICATIONS_SLOT):
        cx, cy = cx * k, (cy - 6) * k
        gd.ellipse((cx - r, cy - r, cx + r, cy + r), fill=255)
    glow = glow.resize((w // ss, h // ss), Image.LANCZOS).filter(ImageFilter.GaussianBlur(34 * scale))
    glow = glow.resize((w, h), Image.BICUBIC).point(lambda v: v * 22 // 255)
    light = Image.new("RGBA", (w, h), (*PAPER, 0))
    light.putalpha(glow)
    img = Image.alpha_composite(img, light)

    # The arrow: a soft line with a rounded chevron, centred between the slots at icon height.
    over = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    od = ImageDraw.Draw(over)
    y = APP_SLOT[1] * k
    x0 = (APP_SLOT[0] + ICON / 2 + 34) * k
    x1 = (APPLICATIONS_SLOT[0] - ICON / 2 - 34) * k
    stroke = round(3.2 * k)
    colour = (*PAPER, 150)
    od.line((x0, y, x1, y), fill=colour, width=stroke)
    head = 15 * k
    for dy in (-head, head):
        od.line((x1 - head, y + dy, x1, y), fill=colour, width=stroke)
    for px, py in ((x0, y), (x1, y), (x1 - head, y - head), (x1 - head, y + head)):
        rr = stroke / 2
        od.ellipse((px - rr, py - rr, px + rr, py + rr), fill=colour)
    img = Image.alpha_composite(img, over)

    # Caption.
    text = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    td = ImageDraw.Draw(text)
    font = load_font(font_path, round(14 * k))
    td.text((w / 2, CAPTION_Y * k), CAPTION, font=font, fill=(*PAPER, 235), anchor="mm")
    img = Image.alpha_composite(img, text)

    img = img.convert("RGB").resize((WINDOW[0] * scale, WINDOW[1] * scale), Image.LANCZOS)

    return img


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", default=OUT, help="output directory (default: Support/dmg)")
    parser.add_argument("--font", help="caption font file")
    args = parser.parse_args()

    font_path = find_font(args.font)
    os.makedirs(args.out, exist_ok=True)
    for scale, name in ((1, "background.png"), (2, "background@2x.png")):
        path = os.path.join(args.out, name)
        # No grain or metadata: the PNGs stay small and byte-stable for the same font.
        render(scale, font_path).save(path, optimize=True)
        print(f"wrote {os.path.relpath(path, ROOT)}")
    band = gradient_at((APP_SLOT[1] + ICON / 2 + 18) / WINDOW[1])
    print(f"font: {font_path}")
    print(
        f"label band {band}: black text {contrast(band, (0, 0, 0)):.1f}:1, "
        f"white text {contrast(band, (255, 255, 255)):.1f}:1, "
        f"caption {contrast(band, PAPER):.1f}:1"
    )


if __name__ == "__main__":
    main()
