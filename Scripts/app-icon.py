#!/usr/bin/env python3
"""Draws Almanac's app icon layers into Almanac/Resources/AppIcon.icon/Assets.

A thick cloth-bound book with one embossed A on warm off-white: flat colours only, no glass,
no gradients. The off-white fill, layer order and effects live in AppIcon.icon/icon.json, the
Icon Composer document Xcode compiles into the asset catalog.

    Scripts/app-icon.py                  # rewrite the SVG layers
    Scripts/app-icon.py --preview <dir>  # and render 1024/128/32/16 px PNGs (light and dark)
"""

import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ICON = os.path.join(ROOT, "Almanac", "Resources", "AppIcon.icon")
ICTOOL = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"

CLOTH = "#C35A3B"
CLOTH_HINGE = "#A6472C"
BOARD = "#8C3B25"
PAPER = "#F5ECDD"
PAPER_LINE = "#DCCBB2"
LIP = "#D47656"


def shifted(path, dx, dy):
    """Moves every x y pair of an absolute SVG path."""
    out, axis = [], 0
    for token in path.split():
        try:
            value = float(token)
        except ValueError:
            out.append(token)
            continue
        out.append(f"{value + (dx if axis % 2 == 0 else dy):g}")
        axis += 1
    return " ".join(out)


def polygon(points):
    return "M " + " L ".join(f"{x:g} {y:g}" for x, y in points) + " Z"


def edge(top, bottom, y):
    """x on the line from top (x, y) to bottom (x, y) at height y."""
    (x0, y0), (x1, y1) = top, bottom
    return x0 + (x1 - x0) * (y - y0) / (y1 - y0)


def serif_a(cx=522, top=316, base=656, half=156, thick=86, thin=40, bar=(538, 574), slab=20):
    """A bookish serif A, heavy enough to read at 16 px: thick right stroke, thinner left
    stroke, crossbar, beaked apex and bracketed slab feet."""
    apex = (cx - 32, cx + 24)
    left, right = cx - half, cx + half
    thick_outer, thick_inner = ((apex[1], top), (right, base)), ((apex[0], top), (right - thick, base))
    thin_outer, thin_inner = ((apex[0], top), (left, base)), ((apex[0] + thin, top), (left + thin, base))
    y0, y1 = bar
    shapes = [
        polygon([(apex[0], top), (apex[1], top), (right, base), (right - thick, base)]),
        polygon([(apex[0], top), (apex[0] + thin, top), (left + thin, base), (left, base)]),
        polygon([(edge(*thin_outer, y0), y0), (edge(*thick_inner, y0), y0),
                 (edge(*thick_inner, y1), y1), (edge(*thin_outer, y1), y1)]),
        polygon([(apex[0] - 30, top), (apex[1], top), (apex[1], top + 16), (apex[0] - 20, top + 16)]),
    ]

    def foot(outer, inner, reach_out, reach_in, flip):
        # Slab from x_a to x_b with concave brackets rising into both edges of the stroke.
        sy, by = base - slab, base - slab - 30
        xo, xi = edge(*outer, by), edge(*inner, by)
        a, b = (xo - reach_out, xi + reach_in) if not flip else (xi - reach_in, xo + reach_out)
        lo, hi = (xo, xi) if not flip else (xi, xo)
        return (f"M {a:g} {base} L {b:g} {base} L {b:g} {sy} Q {hi + (b - hi) * 0.25:g} {sy - 2} {hi:g} {by} "
                f"L {lo:g} {by} Q {lo - (lo - a) * 0.25:g} {sy - 2} {a:g} {sy} Z")

    shapes.append(foot(thin_outer, thin_inner, 36, 30, False))
    shapes.append(foot(thick_outer, thick_inner, 40, 30, True))
    return shapes


LETTER = serif_a()


def rounded(x, y, w, h, spine, edge_radius):
    """A board with tighter corners on the spine side, like a real binding."""
    r1, r2 = spine, edge_radius
    return (f"M {x + r1} {y} H {x + w - r2} Q {x + w} {y} {x + w} {y + r2} V {y + h - r2} "
            f"Q {x + w} {y + h} {x + w - r2} {y + h} H {x + r1} Q {x} {y + h} {x} {y + h - r1} "
            f"V {y + r1} Q {x} {y} {x + r1} {y} Z")


def svg(body):
    # The book's bounding box is centred on the canvas.
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
        f'<g transform="translate(-6 -8)">\n{body}\n</g>\n</svg>\n'
    )


def letter(dx, dy, fill):
    return "\n".join(f'  <path d="{shifted(d, dx, dy)}" fill="{fill}"/>' for d in LETTER)


BOOK = svg(
    "\n".join(
        [
            f'  <path d="{rounded(300, 216, 486, 642, 14, 36)}" fill="{BOARD}"/>',
            f'  <path d="{rounded(280, 198, 482, 632, 8, 22)}" fill="{PAPER}"/>',
            f'  <path d="M 747 240 V 792 M 292 815 H 716" stroke="{PAPER_LINE}" stroke-width="5" fill="none"/>',
            f'  <path d="{rounded(248, 180, 484, 620, 14, 36)}" fill="{CLOTH}"/>',
            f'  <rect x="300" y="180" width="12" height="620" fill="{CLOTH_HINGE}"/>',
        ]
    )
)

# Pressed into the cloth: a shadowed upper lip and a lit lower lip around a paper-coloured A.
EMBOSS = svg("\n".join([letter(0, -7, BOARD), letter(0, 5, LIP), letter(0, 0, PAPER)]))


def main():
    assets = os.path.join(ICON, "Assets")
    os.makedirs(assets, exist_ok=True)
    for name, body in [("book.svg", BOOK), ("letter.svg", EMBOSS)]:
        with open(os.path.join(assets, name), "w") as f:
            f.write(body)
    if "--preview" in sys.argv:
        out = sys.argv[sys.argv.index("--preview") + 1]
        os.makedirs(out, exist_ok=True)
        for rendition in ["Default", "Dark"]:
            for size in [1024, 128, 32, 16]:
                subprocess.run(
                    [ICTOOL, ICON, "--export-image", "--output-file",
                     os.path.join(out, f"icon-{rendition.lower()}-{size}.png"), "--platform", "macOS",
                     "--rendition", rendition, "--width", str(size), "--height", str(size), "--scale", "1"],
                    check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
