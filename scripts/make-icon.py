#!/usr/bin/env python3
"""Generates the placeholder app icon (1024x1024 PNG, no alpha).

Usage: scripts/make-icon.py [output.png]
Requires Pillow (pip install pillow). Replace the result with final artwork when available.
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 4  # supersampling for smooth edges
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else (
    Path(__file__).resolve().parent.parent / "Mintza/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
)

TOP = (38, 156, 190)
BOTTOM = (16, 82, 140)


def gradient(size: int) -> Image.Image:
    image = Image.new("RGB", (size, size))
    pixels = image.load()
    for y in range(size):
        t = y / (size - 1)
        color = tuple(round(TOP[i] + (BOTTOM[i] - TOP[i]) * t) for i in range(3))
        for x in range(size):
            pixels[x, y] = color
    return image


def main() -> None:
    big = SIZE * SCALE
    image = gradient(big)
    draw = ImageDraw.Draw(image)

    def s(value: float) -> int:
        return round(value * SCALE)

    # Speech bubble: rounded body plus a tail at the bottom left.
    left, top, right, bottom = 212, 232, 812, 642
    draw.rounded_rectangle([s(left), s(top), s(right), s(bottom)], radius=s(150), fill="white")
    draw.polygon([(s(300), s(600)), (s(300), s(790)), (s(470), s(630))], fill="white")

    # Three typing dots in the accent color.
    dot_radius = 38
    for cx in (362, 512, 662):
        cy = (top + bottom) / 2
        draw.ellipse(
            [s(cx - dot_radius), s(cy - dot_radius), s(cx + dot_radius), s(cy + dot_radius)],
            fill=(20, 104, 158),
        )

    image = image.resize((SIZE, SIZE), Image.LANCZOS)
    OUT.parent.mkdir(parents=True, exist_ok=True)
    image.save(OUT, format="PNG", optimize=True)
    print(f"wrote {OUT} ({SIZE}x{SIZE}, {image.mode})")


if __name__ == "__main__":
    main()
