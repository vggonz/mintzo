#!/usr/bin/env python3
"""Generates the app icon (1024x1024 PNG, no alpha): an italic "M!" where the dot of the "!" is a speech bubble.

The "!" doubles as the "i" of "Mintzo" ("M!ntzo").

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
    Path(__file__).resolve().parent.parent / "Mintzo/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
)

BACKGROUND_FROM = (96, 64, 255)  # electric violet, top left
BACKGROUND_TO = (255, 70, 130)  # hot pink, bottom right
LETTER = (255, 255, 255)
BANG = (255, 230, 110)
STROKE = 76
ITALIC_DEGREES = 10
LETTER_HEIGHT = 440
LETTER_WIDTH = 387
GAP = 167  # from the right leg of the "M" to the axis of the "!"
BUBBLE_RADIUS = 62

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


def slant(points: list[Point]) -> list[Point]:
    """Leans the artwork to the right around the vertical middle of the canvas."""
    tangent = math.tan(math.radians(ITALIC_DEGREES))
    return [(x + (SIZE / 2 - y) * tangent, y) for x, y in points]


def mask_of(draw_shapes) -> Image.Image:
    mask = Image.new("L", (SIZE * SCALE, SIZE * SCALE), 0)
    draw_shapes(ImageDraw.Draw(mask))
    return mask.resize((SIZE, SIZE), Image.LANCZOS)


def paint(mask: Image.Image, color: tuple[int, int, int], image: Image.Image) -> None:
    image.paste(Image.new("RGB", (SIZE, SIZE), color), (0, 0), mask)


def line_mask(points: list[Point], width: float) -> Image.Image:
    """A round-capped, round-joined line: one quad per segment plus a disc on every vertex."""
    radius = width * SCALE / 2
    scaled = [(x * SCALE, y * SCALE) for x, y in points]

    def shapes(draw: ImageDraw.ImageDraw) -> None:
        for (x0, y0), (x1, y1) in zip(scaled, scaled[1:]):
            length = math.hypot(x1 - x0, y1 - y0)
            nx, ny = (y1 - y0) / length * radius, -(x1 - x0) / length * radius
            draw.polygon([(x0 + nx, y0 + ny), (x1 + nx, y1 + ny), (x1 - nx, y1 - ny), (x0 - nx, y0 - ny)], fill=255)
        for x, y in scaled:
            draw.ellipse([x - radius, y - radius, x + radius, y + radius], fill=255)

    return mask_of(shapes)


def bubble_mask(center: Point, radius: float) -> Image.Image:
    """A filled circle with a small tail at the bottom right: a speech bubble used as the dot of the "!"."""
    cx, cy = center
    tail = [(cx + radius * 0.75, cy + radius * 0.4), (cx + radius * 1.45, cy + radius * 1.35), (cx - radius * 0.15, cy + radius * 0.95)]

    def shapes(draw: ImageDraw.ImageDraw) -> None:
        draw.ellipse([(cx - radius) * SCALE, (cy - radius) * SCALE, (cx + radius) * SCALE, (cy + radius) * SCALE], fill=255)
        draw.polygon([(x * SCALE, y * SCALE) for x, y in tail], fill=255)

    return mask_of(shapes)


def main() -> None:
    top = (SIZE - LETTER_HEIGHT) / 2
    bottom = top + LETTER_HEIGHT

    def artwork(left: float) -> tuple[list[Point], list[Point], Point]:
        letter = slant([
            (left, bottom),
            (left, top),
            (left + LETTER_WIDTH / 2, top + 264),
            (left + LETTER_WIDTH, top),
            (left + LETTER_WIDTH, bottom),
        ])
        axis = left + LETTER_WIDTH + GAP
        stem = slant([(axis, top), (axis, bottom - 175)])
        dot = slant([(axis, bottom - BUBBLE_RADIUS + STROKE / 2)])[0]
        return letter, stem, dot

    # Center the artwork horizontally by its visible extent (the bubble tail sticks out on the right).
    letter, stem, dot = artwork(0)
    min_x = min(x for x, _ in letter) - STROKE / 2
    max_x = max(stem[0][0] + STROKE / 2, dot[0] + BUBBLE_RADIUS * 1.45)
    letter, stem, dot = artwork((SIZE - (max_x - min_x)) / 2 - min_x)

    image = gradient()
    paint(line_mask(letter, STROKE), LETTER, image)
    paint(line_mask(stem, STROKE), BANG, image)
    paint(bubble_mask(dot, BUBBLE_RADIUS), BANG, image)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    image.save(OUT, format="PNG", optimize=True)
    print(f"wrote {OUT} ({SIZE}x{SIZE}, {image.mode})")


if __name__ == "__main__":
    main()
