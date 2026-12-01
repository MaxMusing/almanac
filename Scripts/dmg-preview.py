#!/usr/bin/env python3
"""Composites a static preview of the Almanac.dmg install window, for when Finder can't be
screen-captured (no screen-recording permission, CI, Linux).

    Scripts/dmg-preview.py --app-icon <png> [--folder-icon <png>] [--out <dir>]

Writes dmg-preview-light.png and dmg-preview-dark.png (2x) to --out (default dist/preview): a
macOS-style title bar with traffic lights and the "Almanac" title, Support/dmg/background@2x.png,
the app icon and the Applications folder icon at the positions and size in
Scripts/dmg-settings.py, and Finder-style labels under them in black (light mode) or white (dark
mode). Without --folder-icon a plain blue folder stands in. Icon PNGs are scaled to fit.

On a Mac, icon PNGs can come from e.g.
    sips -s format png <Almanac.app>/Contents/Resources/AppIcon.icns --out app.png
    sips -s format png /System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ApplicationsFolderIcon.icns --out apps.png
"""

import argparse
import importlib.util
import os
import sys

sys.dont_write_bytecode = True  # importing dmg-background.py shouldn't leave Scripts/__pycache__

try:
    from PIL import Image, ImageDraw, ImageFilter
except ImportError:
    sys.exit("Pillow is required: python3 -m pip install Pillow")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCALE = 2

APPEARANCES = {
    # title bar fill, hairline under it, title colour, label colour
    "light": ((236, 236, 236), (210, 210, 210), (77, 77, 77), (0, 0, 0)),
    "dark": ((54, 54, 54), (25, 25, 25), (223, 223, 223), (255, 255, 255)),
}
TRAFFIC = [(255, 95, 87), (254, 188, 46), (40, 200, 64)]


def load_settings():
    """Runs Scripts/dmg-settings.py the way dmgbuild does and returns its names."""
    path = os.path.join(ROOT, "Scripts", "dmg-settings.py")
    scope = {"defines": {"app": "Almanac.app", "background": "background.tiff"}}
    with open(path, encoding="utf-8") as f:
        exec(compile(f.read(), path, "exec"), scope, scope)
    return scope


def background_module():
    path = os.path.join(ROOT, "Scripts", "dmg-background.py")
    spec = importlib.util.spec_from_file_location("dmg_background", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def stand_in_folder(size):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    s = size / 128
    d.rounded_rectangle((10 * s, 24 * s, 56 * s, 40 * s), 6 * s, fill=(86, 160, 224))
    d.rounded_rectangle((10 * s, 32 * s, 118 * s, 108 * s), 8 * s, fill=(110, 180, 238))
    return img


def fit(icon, size):
    icon = icon.convert("RGBA")
    icon.thumbnail((size, size), Image.LANCZOS)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.alpha_composite(icon, ((size - icon.width) // 2, (size - icon.height) // 2))
    return out


def render(appearance, settings, bg, font_path, app_icon, folder_icon):
    bar_fill, hairline, title_colour, label_colour = APPEARANCES[appearance]
    content_w, content_h = settings["CONTENT"]
    bar = settings["TITLE_BAR"]
    k = SCALE
    w, h = content_w * k, (content_h + bar) * k
    radius = 12 * k

    window = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    window.paste(bar_fill, (0, 0, w, bar * k))
    window.alpha_composite(bg.convert("RGBA").resize((content_w * k, content_h * k)), (0, bar * k))
    d = ImageDraw.Draw(window)
    d.line((0, bar * k - 1, w, bar * k - 1), fill=hairline, width=1)
    for i, colour in enumerate(TRAFFIC):
        cx, cy, r = (20 + i * 20) * k, bar * k / 2, 6 * k
        d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=colour)
    bgmod = background_module()
    d.text((w / 2, bar * k / 2), "Almanac", font=bgmod.load_font(font_path, 13 * k), fill=title_colour, anchor="mm")

    icon_px = int(settings["icon_size"]) * k
    label_font = bgmod.load_font(font_path, round(float(settings["text_size"]) * k))
    icons = {settings["app_name"]: app_icon, "Applications": folder_icon}
    for name, (cx, cy) in settings["icon_locations"].items():
        icon = fit(icons[name], icon_px) if icons[name] else stand_in_folder(icon_px)
        x, y = cx * k - icon_px // 2, (cy + bar) * k - icon_px // 2
        window.alpha_composite(icon, (x, y))
        label = os.path.splitext(name)[0] if name.endswith(".app") else name
        d.text((cx * k, y + icon_px + 4 * k), label, font=label_font, fill=label_colour, anchor="mt")

    # Rounded corners and a soft shadow on a neutral desktop.
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, w - 1, h - 1), radius, fill=255)
    window.putalpha(mask)
    pad = 40 * k
    desk = (226, 226, 230) if appearance == "light" else (30, 30, 34)
    canvas = Image.new("RGBA", (w + 2 * pad, h + 2 * pad), (*desk, 255))
    shadow = Image.new("L", canvas.size, 0)
    ImageDraw.Draw(shadow).rounded_rectangle((pad, pad + 8 * k, pad + w, pad + h + 8 * k), radius, fill=110)
    shadow = shadow.filter(ImageFilter.GaussianBlur(16 * k))
    canvas.paste((0, 0, 0, 255), (0, 0), shadow)
    canvas.alpha_composite(window, (pad, pad))
    return canvas.convert("RGB")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--app-icon", required=True, help="PNG of the Almanac app icon")
    parser.add_argument("--folder-icon", help="PNG of the Applications folder icon")
    parser.add_argument("--out", default=os.path.join(ROOT, "dist", "preview"))
    parser.add_argument("--font", help="title and label font (default: as dmg-background.py)")
    args = parser.parse_args()

    settings = load_settings()
    settings["app_name"] = os.path.basename(settings["app"])
    bg = Image.open(os.path.join(ROOT, "Support", "dmg", "background@2x.png"))
    expected = tuple(v * SCALE for v in settings["CONTENT"])
    if bg.size != expected:
        sys.exit(f"background@2x.png is {bg.size}, but dmg-settings.py CONTENT at 2x is {expected}")
    font_path = background_module().find_font(args.font)
    app_icon = Image.open(args.app_icon)
    folder_icon = Image.open(args.folder_icon) if args.folder_icon else None

    os.makedirs(args.out, exist_ok=True)
    for appearance in APPEARANCES:
        path = os.path.join(args.out, f"dmg-preview-{appearance}.png")
        render(appearance, settings, bg, font_path, app_icon, folder_icon).save(path)
        print(f"wrote {path}")


if __name__ == "__main__":
    main()
