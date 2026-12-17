#!/usr/bin/env python3
"""Generates the app icon (1024x1024 PNG, no alpha): a line-art speech bubble holding an "M".

Usage: scripts/make-icon.py [output.png]
Requires Pillow (pip install pillow).
"""
import math
import sys
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 3  # supersampling for smooth edges
OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else (
    Path(__file__).resolve().parent.parent / "Mintza/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
)

BACKGROUND_FROM = (96, 64, 255)  # electric violet, top left
BACKGROUND_TO = (255, 70, 130)  # hot pink, bottom right
BUBBLE = (255, 255, 255)
LETTER = (255, 230, 110)
STROKE = 64

Point = tuple[float, float]


def gradient() -> Image.Image:
    image = Image.new("RGB", (SIZE, SIZE))
    pixels = image.load()
    angle = math.radians(60)
    dx, dy = math.cos(angle), math.sin(angle)
    for y in range(SIZE):
        for x in range(SIZE):
            t = ((x / SIZE - 0.5) * dx + (y / SIZE - 0.5) * dy) / (abs(dx) + abs(dy)) + 0.5
            t = min(1.0, max(0.0, t))
            pixels[x, y] = tuple(round(BACKGROUND_FROM[i] + (BACKGROUND_TO[i] - BACKGROUND_FROM[i]) * t) for i in range(3))
    return image


def arc(cx: float, cy: float, radius: float, start: float, end: float, steps: int = 40) -> list[Point]:
    angles = [math.radians(start + (end - start) * i / steps) for i in range(steps + 1)]
    return [(cx + radius * math.cos(a), cy + radius * math.sin(a)) for a in angles]


def bubble_outline(left: float, top: float, right: float, bottom: float, radius: float) -> list[Point]:
    """A single closed line: rounded body with a pointed tail at the bottom left."""
    tail_start = (400, bottom)
    tail_tip = (230, bottom + 180)
    return (
        arc(right - radius, top + radius, radius, 270, 360)
        + arc(right - radius, bottom - radius, radius, 0, 90)
        + [tail_start, tail_tip]
        + arc(left + radius, bottom - radius, radius, 135, 180)
        + arc(left + radius, top + radius, radius, 180, 270)[1:]
        + [(right - radius, top)]
    )


def stroke(points: list[Point], width: float, color: tuple[int, int, int], image: Image.Image) -> None:
    """Draws a round-capped, round-joined line, supersampled, onto the image."""
    size = SIZE * SCALE
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    scaled = [(x * SCALE, y * SCALE) for x, y in points]
    radius = width * SCALE / 2
    draw.line(scaled, fill=255, width=round(radius * 2), joint="curve")
    for x, y in scaled:
        draw.ellipse([x - radius, y - radius, x + radius, y + radius], fill=255)
    mask = mask.resize((SIZE, SIZE), Image.LANCZOS)
    image.paste(Image.new("RGB", (SIZE, SIZE), color), (0, 0), mask)


def main() -> None:
    image = gradient()
    stroke(bubble_outline(130, 190, 894, 660, 190), STROKE, BUBBLE, image)
    stroke([(330, 548), (330, 322), (512, 494), (694, 322), (694, 548)], STROKE, LETTER, image)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    image.save(OUT, format="PNG", optimize=True)
    print(f"wrote {OUT} ({SIZE}x{SIZE}, {image.mode})")


if __name__ == "__main__":
    main()
