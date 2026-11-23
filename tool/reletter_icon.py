#!/usr/bin/env python3
"""Swap the glyph in the fork's icon assets (K -> H) without touching the rest.

Keeps each file's existing background (white / dark / transparent) and geometry:
the glyph mask is located, erased to the file's own background, and an H is
drawn into the same bounding box with the same teal.

Usage: python3 tool/reletter_icon.py [--write] [--preview out.png]
"""

from __future__ import annotations

import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

TEAL = (15, 144, 132)
TARGETS = (
    "assets/app_icon_2.png",   # android + ios master
    "assets/app_icon.png",     # web / windows
    "assets/app_icon_dark.png",  # ios dark
    "assets/app_icon_fg.png",  # adaptive foreground
    # NOT the macOS assets: those are upstream's interlocking-rings artwork with
    # no letterform, so there is nothing to reletter there.
)


def glyph_bbox(im: Image.Image) -> tuple[int, int, int, int]:
    a = np.array(im.convert("RGBA"))
    mask = (a[:, :, 3] > 128) & (a[:, :, 0] < 120) & (a[:, :, 1] > 90)
    ys, xs = np.where(mask)
    if len(xs) == 0:
        raise SystemExit("no glyph found")
    return int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())


def draw_h(size: tuple[int, int], bbox: tuple[int, int, int, int]) -> Image.Image:
    x0, y0, x1, y1 = bbox
    w = x1 - x0 + 1
    h = y1 - y0 + 1
    stroke = int(round(w * 0.22))
    radius = max(6, int(round(stroke * 0.22)))
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.rounded_rectangle((x0, y0, x0 + stroke, y1), radius=radius, fill=TEAL + (255,))
    d.rounded_rectangle((x1 - stroke, y0, x1, y1), radius=radius, fill=TEAL + (255,))
    mid = y0 + h // 2
    d.rounded_rectangle(
        (x0, mid - stroke // 2, x1, mid + stroke // 2),
        radius=radius,
        fill=TEAL + (255,),
    )
    return layer


def reletters(path: str) -> Image.Image:
    im = Image.open(path).convert("RGBA")
    bbox = glyph_bbox(im)
    a = np.array(im)
    mask = (a[:, :, 3] > 128) & (a[:, :, 0] < 120) & (a[:, :, 1] > 90)
    pad = max(4, (bbox[2] - bbox[0]) // 40)
    # Grow the mask so anti-aliased edges die with the glyph, then fill only
    # those pixels with the *local* background sampled in a ring around the
    # glyph — a rectangle would show as a patch on rounded/card artwork.
    grown = np.array(
        Image.fromarray((mask * 255).astype(np.uint8)).filter(
            ImageFilter.MaxFilter(pad * 2 + 1)
        )
    ) > 0
    y0, y1 = max(0, bbox[1] - 3 * pad), min(im.height, bbox[3] + 3 * pad)
    x0, x1 = max(0, bbox[0] - 3 * pad), min(im.width, bbox[2] + 3 * pad)
    ring = np.zeros_like(mask)
    ring[y0:y1, x0:x1] = True
    ring &= ~grown
    ring_px = a[ring]
    visible = ring_px[ring_px[:, 3] > 8]
    if len(visible):
        values, counts = np.unique(visible[:, :3], axis=0, return_counts=True)
        bg = tuple(int(v) for v in values[np.argmax(counts)]) + (255,)
    else:
        bg = (0, 0, 0, 0)
    a[grown] = bg
    im = Image.fromarray(a, "RGBA")
    im.alpha_composite(draw_h(im.size, bbox))
    return im


def main() -> int:
    args = sys.argv[1:]
    write = "--write" in args
    preview = None
    if "--preview" in args:
        preview = args[args.index("--preview") + 1]
    made: list[tuple[str, Image.Image]] = []
    for path in TARGETS:
        try:
            im = reletters(path)
        except FileNotFoundError:
            continue
        made.append((path, im))
        if write:
            im.save(path)
    if preview:
        tile = Image.new("RGBA", (1024 * len(made), 1024), (40, 40, 40, 255))
        for i, (_, im) in enumerate(made):
            tile.alpha_composite(im.convert("RGBA"), (1024 * i, 0))
        tile.resize((512 * len(made), 512)).save(preview)
    print(("wrote " if write else "previewed ") + ", ".join(p for p, _ in made))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
