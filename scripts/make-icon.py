#!/usr/bin/env python3
"""Generates the app icons (1024x1024 PNG, no alpha): an italic "M!" where the dot of the "!" is a speech bubble.

The "!" doubles as the "i" of "Mintzo" ("M!ntzo").

There is one icon per appearance of the iOS 18+ home screen: "light" (the default icon), "dark" (a near-black
background) and "tinted" (grayscale, which the system recolors with the tint the user picks).

Usage:
    scripts/make-icon.py                        writes the three icons into AppIcon.appiconset
    scripts/make-icon.py dark [output.png]      writes one appearance (into the appiconset unless a path is given)
Requires Pillow (pip install pillow).
"""
import math
import sys
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 3  # supersampling for smooth edges
ICONSET = Path(__file__).resolve().parent.parent / "Mintzo/Resources/Assets.xcassets/AppIcon.appiconset"

STROKE = 76
ITALIC_DEGREES = 10
LETTER_HEIGHT = 440
LETTER_WIDTH = 387
GAP = 167  # from the right leg of the "M" to the axis of the "!"
BUBBLE_RADIUS = 62

Point = tuple[float, float]
Color = tuple[int, int, int]


@dataclass(frozen=True)
class Palette:
    background_from: Color  # top left
    background_to: Color  # bottom right
    letter: Color
    bang: Color  # the stem and the bubble of the "!"


PALETTES = {
    # Electric violet to hot pink.
    "light": Palette((96, 64, 255), (255, 70, 130), (255, 255, 255), (255, 230, 110)),
    # Near-black violet, with the same letters.
    "dark": Palette((22, 16, 56), (58, 18, 56), (255, 255, 255), (255, 230, 110)),
    # Equal channels everywhere: the system maps the gray levels to the user's tint.
    "tinted": Palette((20, 20, 20), (58, 58, 58), (255, 255, 255), (205, 205, 205)),
}
FILENAMES = {"light": "AppIcon.png", "dark": "AppIcon-Dark.png", "tinted": "AppIcon-Tinted.png"}


def gradient(palette: Palette) -> Image.Image:
    image = Image.new("RGB", (SIZE, SIZE))
    pixels = image.load()
    angle = math.radians(60)
    dx, dy = math.cos(angle), math.sin(angle)
    start, end = palette.background_from, palette.background_to
    for y in range(SIZE):
        for x in range(SIZE):
            t = ((x / SIZE - 0.5) * dx + (y / SIZE - 0.5) * dy) / (abs(dx) + abs(dy)) + 0.5
            t = min(1.0, max(0.0, t))
            pixels[x, y] = tuple(round(start[i] + (end[i] - start[i]) * t) for i in range(3))
    return image


def slant(points: list[Point]) -> list[Point]:
    """Leans the artwork to the right around the vertical middle of the canvas."""
    tangent = math.tan(math.radians(ITALIC_DEGREES))
    return [(x + (SIZE / 2 - y) * tangent, y) for x, y in points]


def mask_of(draw_shapes) -> Image.Image:
    mask = Image.new("L", (SIZE * SCALE, SIZE * SCALE), 0)
    draw_shapes(ImageDraw.Draw(mask))
    return mask.resize((SIZE, SIZE), Image.LANCZOS)


def paint(mask: Image.Image, color: Color, image: Image.Image) -> None:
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


def draw_icon(appearance: str) -> Image.Image:
    palette = PALETTES[appearance]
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

    image = gradient(palette)
    paint(line_mask(letter, STROKE), palette.letter, image)
    paint(line_mask(stem, STROKE), palette.bang, image)
    paint(bubble_mask(dot, BUBBLE_RADIUS), palette.bang, image)
    return image


def write_icon(appearance: str, out: Path) -> None:
    image = draw_icon(appearance)
    out.parent.mkdir(parents=True, exist_ok=True)
    image.save(out, format="PNG", optimize=True)
    print(f"wrote {out} ({appearance}, {SIZE}x{SIZE}, {image.mode})")


def main(arguments: list[str]) -> None:
    if not arguments:
        for appearance, filename in FILENAMES.items():
            write_icon(appearance, ICONSET / filename)
        return
    appearance = arguments[0]
    if appearance not in PALETTES or len(arguments) > 2:
        sys.exit(f"usage: make-icon.py [{'|'.join(PALETTES)} [output.png]]")
    write_icon(appearance, Path(arguments[1]) if len(arguments) > 1 else ICONSET / FILENAMES[appearance])


if __name__ == "__main__":
    main(sys.argv[1:])
