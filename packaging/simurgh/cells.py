#!/usr/bin/env python3
"""The Simurgh as console cells, for the installer (docs/assets/simurgh).

    packaging/simurgh/cells.py SVG COLUMNS > crates/simurvan-installer/src/tui/simurgh-COLUMNS.txt
    packaging/simurgh/cells.py SVG|PNG --mask WIDTH > crates/simurvan-installer/src/tui/simurgh-mask.txt

Renders the logo's bird (the slate plate left out) with rsvg-convert at
COLUMNS pixels wide, then folds every two pixel rows into one row of cells
drawn with the console font's half blocks: a cell is twice as tall as wide,
so each half is a square pixel. A pixel is ink when the bird covers at
least half of it. Blank rows and columns around the bird are trimmed.

--mask writes the bird as a 1-bit mask WIDTH pixels wide, one row per
line in hexadecimal (most significant bit first): the installer samples it
at any size, in quadrant sub-cells, to gather, fly and land the bird (ADR
0084). From a PNG render (docs/assets/simurgh/simurgh-1024.png) the bird is
its gold pixels; the plate is slate.
"""
import re
import subprocess
import sys
import tempfile

from PIL import Image


def bird_only(svg):
    # The plate is the first <rect>; the bird is everything else.
    return re.sub(r"<rect[^>]*/>", "", svg, count=1)


def gold(src):
    """The bird's coverage from a PNG render: its saffron, not the plate."""
    im = Image.open(src).convert("RGBA")
    out = Image.new("L", im.size)
    px, mp = im.load(), out.load()
    for y in range(im.size[1]):
        for x in range(im.size[0]):
            r, g, b, a = px[x, y]
            mp[x, y] = 255 if a > 128 and r > 120 and r - b > 40 else 0
    return out


def coverage(src):
    if src.endswith(".png"):
        return gold(src)
    svg = bird_only(open(src, encoding="utf-8").read())
    with tempfile.NamedTemporaryFile(suffix=".svg", mode="w") as s, \
            tempfile.NamedTemporaryFile(suffix=".png") as p:
        s.write(svg)
        s.flush()
        subprocess.run(["rsvg-convert", "-w", "2048", "-o", p.name, s.name], check=True)
        return Image.open(p.name).convert("RGBA").getchannel("A")


def mask(src, width):
    img = coverage(src)
    img = img.crop(img.getbbox())
    w, h = img.size
    rows = round(h * width / w)
    img = img.resize((width, rows), Image.LANCZOS)
    for y in range(rows):
        bits = "".join("1" if img.getpixel((x, y)) >= 128 else "0" for x in range(width))
        print(f"{int(bits, 2):0{width // 4}x}")


def main():
    if len(sys.argv) == 4 and sys.argv[2] == "--mask":
        mask(sys.argv[1], int(sys.argv[3]))
        return
    src, cols = sys.argv[1], int(sys.argv[2])
    svg = bird_only(open(src, encoding="utf-8").read())
    with tempfile.NamedTemporaryFile(suffix=".svg", mode="w") as s, \
            tempfile.NamedTemporaryFile(suffix=".png") as p:
        s.write(svg)
        s.flush()
        # Rendered large, then cut to the bird and scaled: crisper edges.
        subprocess.run(["rsvg-convert", "-w", "2048", "-o", p.name, s.name], check=True)
        img = Image.open(p.name).convert("RGBA").getchannel("A")
    img = img.crop(img.getbbox())
    w, h = img.size
    rows = round(h * cols / w)
    rows += rows % 2
    img = img.resize((cols, rows), Image.LANCZOS)
    ink = [[img.getpixel((x, y)) >= 128 for x in range(cols)] for y in range(rows)]
    out = []
    for y in range(0, rows, 2):
        line = ""
        for x in range(cols):
            top, bottom = ink[y][x], ink[y + 1][x]
            line += {(True, True): "\u2588", (True, False): "\u2580",
                     (False, True): "\u2584", (False, False): " "}[(top, bottom)]
        out.append(line.rstrip())
    while out and not out[0].strip():
        out.pop(0)
    while out and not out[-1].strip():
        out.pop()
    print("\n".join(out))


if __name__ == "__main__":
    main()
