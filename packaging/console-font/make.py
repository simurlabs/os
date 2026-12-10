#!/usr/bin/env python3
"""Simurvan's console font: Terminus Bold with the glyphs the installer and
the tools draw that Terminus lacks (check, cross, spinner, dots, bars,
rounded corners, half blocks, quadrants).

    packaging/console-font/make.py OUT_DIR [TERMINUS_PKG]

Reads the pinned terminus-font package (terminus.lock: URL and sha256;
downloaded when TERMINUS_PKG is not given), and writes
OUT_DIR/simurvan-{16,20,24,28,32}.psf.gz: PSF2, 512 glyphs, a Unicode table.
A console font holds at most 512 glyphs and Terminus fills them, so each
added glyph takes the slot of a Cyrillic letter used only by languages
outside the installer's reach (U+0492..U+04FF), in glyph order. The output
is the same bytes on every run (gzip without a time stamp).

Terminus is under the SIL Open Font License 1.1: a changed font may not
carry its Reserved Font Name, hence "simurvan-N" (OFL.txt beside this file).
"""
import gzip
import hashlib
import io
import math
import os
import struct
import subprocess
import sys
import tarfile
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
SIZES = (16, 20, 24, 28, 32)
# The slots given up: every code point of the glyph in this range.
FREE_LO, FREE_HI = 0x0492, 0x04FF


def lock():
    v = {}
    with open(os.path.join(HERE, "terminus.lock"), encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                k, _, val = line.partition("=")
                v[k] = val
    return v["URL"], v["SHA256"]


def package(path):
    url, sha = lock()
    if path:
        data = open(path, "rb").read()
    else:
        with urllib.request.urlopen(url, timeout=120) as r:
            data = r.read()
    got = hashlib.sha256(data).hexdigest()
    if got != sha:
        sys.exit(f"terminus-font: sha256 {got}, terminus.lock wants {sha}")
    tar = subprocess.run(["zstd", "-dc"], input=data, capture_output=True, check=True).stdout
    return tarfile.open(fileobj=io.BytesIO(tar))


def load(raw):
    """Glyphs (bytes each), width, height, and each glyph's Unicode entries
    (a list of code-point tuples: one element for a character, more for a
    sequence)."""
    d = gzip.decompress(raw)
    if d[:4] == b"\x72\xb5\x4a\x86":
        _, _, hs, flags, n, cb, h, w = struct.unpack("<8I", d[:32])
        glyphs = [d[hs + i * cb : hs + (i + 1) * cb] for i in range(n)]
        uni = [[] for _ in range(n)]
        if flags & 1:
            rest = d[hs + n * cb :]
            for g, entry in enumerate(rest.split(b"\xff")[:n]):
                parts = entry.split(b"\xfe")
                for ch in parts[0].decode("utf-8"):
                    uni[g].append((ord(ch),))
                for seq in parts[1:]:
                    uni[g].append(tuple(ord(c) for c in seq.decode("utf-8")))
        return glyphs, w, h, uni
    if d[:2] == b"\x36\x04":
        mode, cs = d[2], d[3]
        n = 512 if mode & 1 else 256
        glyphs = [d[4 + i * cs : 4 + (i + 1) * cs] for i in range(n)]
        uni = [[] for _ in range(n)]
        vals = struct.unpack(f"<{(len(d) - 4 - n * cs) // 2}H", d[4 + n * cs :])
        g, seq = 0, None
        for v in vals:
            if v == 0xFFFF:
                if seq:
                    uni[g].append(tuple(seq))
                g, seq = g + 1, None
            elif v == 0xFFFE:
                if seq:
                    uni[g].append(tuple(seq))
                seq = []
            elif seq is not None:
                seq.append(v)
            else:
                uni[g].append((v,))
        return glyphs, 8, cs, uni
    raise ValueError("not a PSF font")


def bits(glyph, w, h):
    row = (w + 7) // 8
    return [[(glyph[y * row + x // 8] >> (7 - x % 8)) & 1 for x in range(w)] for y in range(h)]


def pack(px, w, h):
    row = (w + 7) // 8
    out = bytearray(row * h)
    for y in range(h):
        for x in range(w):
            if px[y][x]:
                out[y * row + x // 8] |= 0x80 >> (x % 8)
    return bytes(out)


def bbox(px):
    ys = [y for y, r in enumerate(px) if any(r)]
    xs = [x for r in px for x, v in enumerate(r) if v]
    return min(xs), min(ys), max(xs) + 1, max(ys) + 1


def draw(w, h, inside):
    """A glyph from `inside(x, y)` in pixel units, sampled 4x4 per pixel."""
    s = 4
    px = [[0] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            hit = sum(
                inside(x + (i + 0.5) / s, y + (j + 0.5) / s) for i in range(s) for j in range(s)
            )
            px[y][x] = 1 if hit * 2 >= s * s else 0
    return px


def seg(px, py, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(px - (ax + t * dx), py - (ay + t * dy))


def extra(glyphs, w, h, uni):
    """The added glyphs, drawn to sit with Terminus Bold's own: the stroke
    of its `|`, the box of its `O`, the row of its `─`."""
    find = {cp[0]: g for g, es in enumerate(uni) for cp in es if len(cp) == 1}
    bar = bits(glyphs[find[ord("|")]], w, h)
    t = max(sum(r) for r in bar)  # stroke width in pixels
    x0, y0, x1, y1 = bbox(bits(glyphs[find[ord("O")]], w, h))
    cx, cy = w / 2, (y0 + y1) / 2
    # Round, the whole cell wide (a glyph as narrow as O is too small to
    # tell its halves apart at 8x16); a ring thinner than a stem.
    r = w / 2 - 0.25
    rt = max(1.0, round(t * 0.6))
    line = bits(glyphs[find[0x2500]], w, h)
    ly = [y for y, row in enumerate(line) if any(row)]
    lmid = (ly[0] + ly[-1] + 1) / 2

    def ring(x, y):
        d = math.hypot(x - cx, y - cy)
        return r - rt <= d <= r

    def disk(x, y):
        return math.hypot(x - cx, y - cy) <= r

    def half(side):
        def f(x, y):
            if ring(x, y):
                return True
            if not disk(x, y):
                return False
            return {"l": x <= cx, "r": x >= cx, "u": y <= cy, "d": y >= cy}[side]

        return f

    # The check: short stroke down to the low point, long one up; in O's box.
    hw = t / 2 + 0.05
    # The cell's width, O's height.
    ax0, ax1 = t / 2, w - t / 2
    lx, ly_ = ax0, cy + (y1 - y0) * 0.05
    mx, my = ax0 + (ax1 - ax0) * 0.38, y1 - t / 2
    ux, uy = ax1, y0 + t / 2

    def check(x, y):
        return seg(x, y, lx, ly_, mx, my) <= hw or seg(x, y, mx, my, ux, uy) <= hw

    side = ax1 - ax0
    sy0 = cy - side / 2

    def cross(x, y):
        return (
            seg(x, y, ax0, sy0, ax1, sy0 + side) <= hw
            or seg(x, y, ax1, sy0, ax0, sy0 + side) <= hw
        )

    def lower_eighth(x, y):
        return y >= h - max(1, round(h / 8))

    # Half blocks, exact to the pixel row: two QR modules per cell, one
    # over the other (the recovery key's code on the installer's console).
    def upper_half(x, y):
        return y < h / 2

    def lower_half(x, y):
        return y >= h / 2

    def heavy(x, y):
        return abs(y - lmid) <= t

    # Rounded box corners on the box-drawing lines' own row, column and
    # weight, so a card's corner meets its ─ and │ without a step.
    vline = bits(glyphs[find[0x2502]], w, h)
    vx = [x for x in range(w) if any(row[x] for row in vline)]
    vmid = (vx[0] + vx[-1] + 1) / 2
    lw = (len(ly) + len(vx)) / 4  # half the stroke

    def corner(right, down):
        # The arc's centre sits where the two strokes would cross if bent.
        rad = min(w - vmid if right else vmid, h - lmid if down else lmid, w * 0.6)
        ox = vmid + (rad if right else -rad)
        oy = lmid + (rad if down else -rad)

        def f(x, y):
            beyond_x = x >= ox if right else x <= ox
            beyond_y = y >= oy if down else y <= oy
            if beyond_x and abs(y - lmid) <= lw:
                return True
            if beyond_y and abs(x - vmid) <= lw:
                return True
            on_side = (x <= ox if right else x >= ox) and (y <= oy if down else y >= oy)
            return on_side and abs(math.hypot(x - ox, y - oy) - rad) <= lw

        return f

    def left_half(x, y):
        return x < w / 2

    def right_half(x, y):
        return x >= w / 2

    # Quadrants: the installer's Simurgh is drawn in them, two by two
    # sub-cells to a cell, so it moves and beats its wings by half a cell.
    def quad(ul, ur, ll, lr):
        def f(x, y):
            left, top = x < w / 2, y < h / 2
            return {(True, True): ul, (False, True): ur, (True, False): ll, (False, False): lr}[(left, top)]

        return f

    def tri(x, y):  # ▸ small right-pointing triangle, in O's box
        a = (y1 - y0) * 0.3
        return x0 + 0.5 <= x <= x1 - 0.5 and abs(y - cy) <= a * (x1 - 0.5 - x) / (x1 - x0 - 1)

    return {
        0x2713: check,  # ✓
        0x2715: cross,  # ✕
        0x25D0: half("l"),  # ◐
        0x25D1: half("r"),  # ◑
        0x25D2: half("d"),  # ◒
        0x25D3: half("u"),  # ◓
        0x25CF: disk,  # ●
        0x25CB: ring,  # ○
        0x2580: upper_half,  # ▀
        0x2584: lower_half,  # ▄
        0x2581: lower_eighth,  # ▁
        0x2501: heavy,  # ━
        0x25B8: tri,  # ▸
        0x256D: corner(True, True),  # ╭
        0x256E: corner(False, True),  # ╮
        0x256F: corner(False, False),  # ╯
        0x2570: corner(True, False),  # ╰
        0x258C: left_half,  # ▌
        0x2590: right_half,  # ▐
        0x2596: quad(0, 0, 1, 0),  # ▖
        0x2597: quad(0, 0, 0, 1),  # ▗
        0x2598: quad(1, 0, 0, 0),  # ▘
        0x2599: quad(1, 0, 1, 1),  # ▙
        0x259A: quad(1, 0, 0, 1),  # ▚
        0x259B: quad(1, 1, 1, 0),  # ▛
        0x259C: quad(1, 1, 0, 1),  # ▜
        0x259D: quad(0, 1, 0, 0),  # ▝
        0x259E: quad(0, 1, 1, 0),  # ▞
        0x259F: quad(0, 1, 1, 1),  # ▟
    }


def psf2(glyphs, w, h, uni):
    n, cb = len(glyphs), len(glyphs[0])
    out = bytearray(struct.pack("<8I", 0x864AB572, 0, 32, 1, n, cb, h, w))
    for g in glyphs:
        out += g
    for es in uni:
        singles = "".join(chr(e[0]) for e in es if len(e) == 1)
        out += singles.encode("utf-8")
        for e in es:
            if len(e) > 1:
                out += b"\xfe" + "".join(chr(c) for c in e).encode("utf-8")
        out += b"\xff"
    return bytes(out)


def make(tar, size):
    raw = tar.extractfile(f"usr/share/kbd/consolefonts/ter-v{size}b.psf.gz").read()
    glyphs, w, h, uni = load(raw)
    shapes = extra(glyphs, w, h, uni)
    have = {e[0] for es in uni for e in es if len(e) == 1}
    clash = have & shapes.keys()
    if clash:
        sys.exit(f"ter-v{size}b already has {sorted(map(hex, clash))}: drop them from extra()")
    free = [
        g
        for g, es in enumerate(uni)
        if es and all(len(e) == 1 and FREE_LO <= e[0] <= FREE_HI for e in es)
    ]
    if len(free) < len(shapes):
        sys.exit(f"ter-v{size}b: {len(free)} slots to give up, {len(shapes)} glyphs to add")
    glyphs = list(glyphs)
    for g, (cp, f) in zip(free, sorted(shapes.items())):
        glyphs[g] = pack(draw(w, h, f), w, h)
        uni[g] = [(cp,)]
    return psf2(glyphs, w, h, uni)


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    out = sys.argv[1]
    tar = package(sys.argv[2] if len(sys.argv) == 3 else None)
    os.makedirs(out, exist_ok=True)
    for size in SIZES:
        data = make(tar, size)
        buf = io.BytesIO()
        with gzip.GzipFile(filename="", mode="wb", fileobj=buf, mtime=0, compresslevel=9) as z:
            z.write(data)
        with open(os.path.join(out, f"simurvan-{size}.psf.gz"), "wb") as f:
            f.write(buf.getvalue())


if __name__ == "__main__":
    main()
