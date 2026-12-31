#!/usr/bin/env python3
"""Fails when an item icon is missing, blank, the wrong size or identical to
another, or a HUD glyph leaves its band.

Usage: check-icons.py <resource pack .mcpack or unpacked folder>

A dependency-free port of the studio's check-icons.cjs (node and pngjs), rule
for rule, so the resource pack self-test needs nothing beyond python3. Also
the PNG reader and writer that self-test shares.
"""
import hashlib
import json
import os
import struct
import sys
import zipfile
import zlib

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def _chunks(data):
    at = 8
    while at + 8 <= len(data):
        size = struct.unpack(">I", data[at:at + 4])[0]
        yield data[at + 4:at + 8], data[at + 8:at + 8 + size]
        at += size + 12


def png_size(data):
    """(width, height) from the header, or raises ValueError."""
    if data[:8] != PNG_MAGIC or data[12:16] != b"IHDR":
        raise ValueError("not a png")
    return struct.unpack(">II", data[16:24])


def read_png(data):
    """(width, height, RGBA bytes) of a non-interlaced png: 8-bit RGB or RGBA, or indexed at 1, 2, 4 or 8 bits."""
    width, height = png_size(data)
    depth, colour, _, _, interlace = struct.unpack(">BBBBB", data[24:29])
    if colour not in (2, 3, 6) or interlace or depth != 8 and not (colour == 3 and depth in (1, 2, 4)):
        raise ValueError("only 8-bit RGB or RGBA, or indexed, not interlaced, is read")
    channels = {2: 3, 3: 1, 6: 4}[colour]
    stride = (width * channels * depth + 7) // 8
    step = max(1, channels * depth // 8)
    raw = zlib.decompress(b"".join(body for kind, body in _chunks(data) if kind == b"IDAT"))
    if len(raw) != height * (stride + 1):
        raise ValueError("the pixel data has the wrong length")
    rows, above = [], bytes(stride)
    for y in range(height):
        kind = raw[y * (stride + 1)]
        row = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        if kind == 0:
            pass
        elif kind == 1:
            for i in range(step, stride):
                row[i] = (row[i] + row[i - step]) & 255
        elif kind == 2:
            for i in range(stride):
                row[i] = (row[i] + above[i]) & 255
        elif kind == 3:
            for i in range(stride):
                left = row[i - step] if i >= step else 0
                row[i] = (row[i] + (left + above[i]) // 2) & 255
        elif kind == 4:
            for i in range(stride):
                a = row[i - step] if i >= step else 0
                b = above[i]
                c = above[i - step] if i >= step else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                nearest = a if pa <= pb and pa <= pc else b if pb <= pc else c
                row[i] = (row[i] + nearest) & 255
        else:
            raise ValueError("unknown filter %d" % kind)
        rows.append(bytes(row))
        above = row
    if channels == 4:
        return width, height, b"".join(rows)
    rgba = bytearray()
    if colour == 3:
        parts = dict(_chunks(data))
        palette = parts[b"PLTE"]
        alphas = parts.get(b"tRNS", b"")
        for row in rows:
            indexes = row if depth == 8 else [(row[x * depth // 8] >> (8 - depth - x * depth % 8)) & ((1 << depth) - 1) for x in range(width)]
            for index in indexes:
                rgba += palette[index * 3:index * 3 + 3] + bytes([alphas[index] if index < len(alphas) else 255])
        return width, height, bytes(rgba)
    for row in rows:
        for x in range(width):
            rgba += row[x * 3:x * 3 + 3] + b"\xff"
    return width, height, bytes(rgba)


def write_png(width, height, rgba):
    """An 8-bit RGBA png of the pixels."""
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    stride = width * 4
    raw = b"".join(b"\x00" + rgba[y * stride:(y + 1) * stride] for y in range(height))
    return (PNG_MAGIC + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


class Pack:
    """Reads members of a .mcpack or an unpacked folder."""

    def __init__(self, path):
        self.zip = zipfile.ZipFile(path) if os.path.isfile(path) else None
        self.dir = path

    def exists(self, name):
        if self.zip:
            return name in self.zip.namelist()
        return os.path.isfile(os.path.join(self.dir, name))

    def read(self, name):
        if self.zip:
            return self.zip.read(name)
        with open(os.path.join(self.dir, name), "rb") as handle:
            return handle.read()


def check(pack):
    """(failures, icon count, glyph count) for a Pack."""
    fail, seen = [], {}
    atlas = json.loads(pack.read("textures/item_texture.json"))["texture_data"]
    for key, entry in atlas.items():
        ref = entry["textures"]
        name = (ref[0] if isinstance(ref, list) else ref) + ".png"
        if not pack.exists(name):
            fail.append("%s: no file %s" % (key, name))
            continue
        try:
            width, height, rgba = read_png(pack.read(name))
        except (ValueError, zlib.error, struct.error) as err:
            fail.append("%s: unreadable png (%s)" % (key, err))
            continue
        drawn = [rgba[i:i + 4] for i in range(0, len(rgba), 4) if rgba[i + 3]]
        if (width, height) != (16, 16):
            fail.append("%s: %dx%d, want 16x16" % (key, width, height))
        if len(drawn) < 24:
            fail.append("%s: only %d drawn pixels" % (key, len(drawn)))
        if len(set(drawn)) < 3:
            fail.append("%s: only %d colours" % (key, len(set(drawn))))
        digest = hashlib.sha256(rgba).hexdigest()
        if digest in seen:
            fail.append("%s: identical to %s" % (key, seen[digest]))
        else:
            seen[digest] = key

    cells = {}
    width, height, rgba = read_png(pack.read("font/glyph_E3.png"))
    if (width, height) != (256, 256):
        fail.append("glyph_E3.png is %dx%d, want 256x256" % (width, height))
        return fail, len(seen), 0
    for cell in range(256):
        top, bottom, right = 99, -1, -1
        block = bytearray()
        for y in range(16):
            start = ((cell // 16 * 16 + y) * 256 + cell % 16 * 16) * 4
            line = rgba[start:start + 64]
            block += line
            for x in range(16):
                if line[x * 4 + 3]:
                    top, bottom, right = min(top, y), max(bottom, y), max(right, x)
        if bottom < 0:
            continue
        ident = "U+E3%02X" % cell
        digest = hashlib.sha256(bytes(block)).hexdigest()
        if top < 3 or bottom > 11 or right > 8:
            fail.append("%s: drawn outside rows 3-11, columns 0-8" % ident)
        if digest in cells:
            fail.append("%s: identical to %s" % (ident, cells[digest]))
        else:
            cells[digest] = ident
    return fail, len(seen), len(cells)


def main(argv):
    if len(argv) != 2:
        sys.stderr.write("usage: check-icons.py <resource pack .mcpack or unpacked folder>\n")
        return 2
    fail, icons, glyphs = check(Pack(argv[1]))
    if fail:
        sys.stderr.write("\n".join(fail) + "\n")
        return 1
    print("ok: %d item icons, %d glyphs" % (icons, glyphs))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
