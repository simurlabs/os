#!/usr/bin/env python3
"""A PNG of an installer screen as the Linux console draws it: each cell's
glyph from a Simurvan console font, in its colour on its ground.

    packaging/console-font/screen.py FONT.psf.gz SCREEN.cells OUT.png

SCREEN.cells is what `simurvan-installer --render DIR` writes for a screen
(its first line the width and height in cells, then one line per cell:
the glyph, its colour and its ground as RRGGBB). A glyph the font lacks
is drawn as the console draws it, as `?`. No dependency beyond Python.
"""
import struct
import sys
import zlib

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from make import bits, load  # noqa: E402


def rgb(h):
    return bytes((int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)))


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    font, cells, out = sys.argv[1:4]
    glyphs, w, h, uni = load(open(font, "rb").read())
    find = {e[0]: g for g, es in enumerate(uni) for e in es if len(e) == 1}
    lines = open(cells, encoding="utf-8").read().split("\n")
    cols, rows = map(int, lines[0].split())
    shapes = {}
    W, H = cols * w, rows * h
    img = [bytearray(W * 3) for _ in range(H)]
    missing = set()
    for i in range(cols * rows):
        sym, fg, bg = lines[1 + i].split("\t")
        ch = ord(sym[0]) if sym else 32
        if ch not in find:
            missing.add(ch)
        g = find.get(ch, find[ord("?")])
        if g not in shapes:
            shapes[g] = bits(glyphs[g], w, h)
        px, f, b = shapes[g], rgb(fg), rgb(bg)
        cx, cy = i % cols, i // cols
        for y in range(h):
            row = img[cy * h + y]
            o = cx * w * 3
            row[o : o + w * 3] = b"".join(f if v else b for v in px[y])
    raw = b"".join(b"\x00" + bytes(r) for r in img)

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    open(out, "wb").write(png)
    if missing:
        print("not in the font:", " ".join(f"U+{c:04X}" for c in sorted(missing)), file=sys.stderr)


if __name__ == "__main__":
    main()
