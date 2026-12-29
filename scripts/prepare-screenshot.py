#!/usr/bin/env python3
"""Cleans a screenshot taken with `xcrun simctl io <device> screenshot` (8-bit RGBA PNG) in place.

The simulator leaves two marks that a real iPhone does not: a 1 pt black square at the top-left corner (the collapsed
Dynamic Island view) and, now and then, the Dynamic Island itself drawn as a black pill. This script

  * exits with status 3 and leaves the file alone when the pill is there (the caller takes the picture again),
  * paints the corner square over with the pixels beside it, and
  * drops the alpha channel (all 255), because the App Store rejects screenshots that have one.

Only the Python standard library is used. Usage: prepare-screenshot.py <file.png>
"""
import os
import struct
import sys
import zlib

ISLAND_EXIT = 3
DARK = 40
# The Dynamic Island area and the corner square, measured on a 1320 px wide screenshot.
ISLAND_BOX = (470, 40, 720, 135)
ISLAND_MIN_DARK_PIXELS = 2000
CORNER = 8


def fail(message):
    print(f"prepare-screenshot: {message}", file=sys.stderr)
    sys.exit(1)


def read_png(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        fail("not a PNG file")
    pos, idat, srgb, header = 8, [], None, None
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat.append(body)
        elif kind == b"sRGB":
            srgb = body
        pos += 12 + length
    if header is None or not idat:
        fail("PNG without header or image data")
    width, height, depth, color, _, _, interlace = header
    if (depth, color, interlace) != (8, 6, 0):
        fail(f"expected an 8-bit RGBA PNG without interlacing, got depth {depth}, colour type {color}, interlace {interlace}")
    return width, height, srgb, zlib.decompress(b"".join(idat))


def unfilter(raw, width, height, bpp=4):
    stride = width * bpp
    if len(raw) != height * (stride + 1):
        fail("unexpected amount of image data")
    out = bytearray(height * stride)
    prev = bytes(stride)
    pos = 0
    for y in range(height):
        kind = raw[pos]
        row = raw[pos + 1:pos + 1 + stride]
        pos += 1 + stride
        if kind == 0:
            cur = bytearray(row)
        elif kind == 1:
            cur = bytearray(row)
            for i in range(bpp, stride):
                cur[i] = (cur[i] + cur[i - bpp]) & 255
        elif kind == 2:
            cur = bytearray((a + b) & 255 for a, b in zip(row, prev))
        elif kind == 3:
            cur = bytearray(row)
            for i in range(stride):
                left = cur[i - bpp] if i >= bpp else 0
                cur[i] = (cur[i] + ((left + prev[i]) >> 1)) & 255
        elif kind == 4:
            cur = bytearray(row)
            for i in range(stride):
                a = cur[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                cur[i] = (cur[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        else:
            fail(f"unknown PNG filter {kind}")
        out[y * stride:(y + 1) * stride] = cur
        prev = cur
    return out


def luma(pixels, width, x, y):
    i = (y * width + x) * 4
    return (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) // 1000


def chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


def main():
    if len(sys.argv) != 2:
        fail("usage: prepare-screenshot.py <file.png>")
    path = sys.argv[1]
    width, height, srgb, raw = read_png(path)
    pixels = unfilter(raw, width, height)
    scale = width / 1320

    x0, y0, x1, y1 = (round(v * scale) for v in ISLAND_BOX)
    dark = sum(1 for y in range(y0, y1) for x in range(x0, x1) if luma(pixels, width, x, y) < DARK)
    if dark >= ISLAND_MIN_DARK_PIXELS * scale * scale:
        print(f"prepare-screenshot: the Dynamic Island is drawn ({dark} dark pixels)")
        sys.exit(ISLAND_EXIT)

    if pixels[3::4].count(255) != width * height:
        fail("the screenshot has transparent pixels")

    corner = round(CORNER * scale)
    if luma(pixels, width, 0, 0) < DARK:
        for y in range(corner):
            source = (y * width + corner) * 4
            for x in range(corner):
                target = (y * width + x) * 4
                pixels[target:target + 3] = pixels[source:source + 3]
        print("prepare-screenshot: corner mark removed")

    rgb = bytearray(width * height * 3)
    for channel in range(3):
        rgb[channel::3] = pixels[channel::4]
    stride = width * 3
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        rows += rgb[y * stride:(y + 1) * stride]

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    if srgb is not None:
        png += chunk(b"sRGB", srgb)
    png += chunk(b"IDAT", zlib.compress(bytes(rows), 9)) + chunk(b"IEND", b"")
    temporary = path + ".tmp"
    with open(temporary, "wb") as handle:
        handle.write(png)
    os.replace(temporary, path)


if __name__ == "__main__":
    main()
