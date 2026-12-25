#!/usr/bin/env python3
"""The print the Fingerprint room draws (ADR 0325), written to
shell/components/FingerprintPrint.js.

A whorl as a real finger's ridges run: an orientation field with two
cores and two deltas (each ridge turns half a turn around a core, and
the other way around a delta), its ridges drawn as evenly spaced lines
along that field, inside the fingertip's oval. The centre is one short S
through the middle of the two cores, with no tiny rings round them.

Each ridge is cut where it crosses from one zone of the finger to the
next (the middle, the tip, the right, the lower half, the left: the order
the room asks for them), so the room lights the part of the print the
person just laid on the reader. Every number is fixed: the same file on
every run (tests/shell_fingerprint_test.sh holds it to this script).

Usage: make-fingerprint.py OUT.js
"""
import cmath
import json
import math
import sys

W, H = 260, 300  # the print's box, in the room's pixels at scale 1
OX, OY, RA, RB = W / 2, H * 0.5, W * 0.46, H * 0.49  # the fingertip's oval
CORE = complex(W * 0.45, H * 0.425)
CORE2 = complex(W * 0.56, H * 0.465)
DELTA = complex(W * 0.12, H * 0.74)
DELTA2 = complex(W * 0.88, H * 0.72)
GAP = 6.6  # between two ridges
STEP = 1.0  # along a ridge
PC = complex(W * 0.5, H * 0.46)  # the zones' centre


def inside(x, y, margin=0.0):
    return ((x - OX) / (RA - margin)) ** 2 + ((y - OY) / (RB - margin)) ** 2 <= 1


def theta(x, y):
    z = complex(x, y)
    return 0.5 * (cmath.phase(z - CORE) + cmath.phase(z - CORE2) - cmath.phase(z - DELTA) - cmath.phase(z - DELTA2))


def zone(x, y):
    """0 the middle, 1 the tip, 2 the right, 3 the lower half, 4 the left;
    the edges between them curve with the ridges' own turn."""
    z = complex(x, y) - PC
    r = abs(complex(z.real / RA, z.imag / RB))
    if r < 0.38:
        return 0
    a = math.degrees(cmath.phase(z)) + 38 * r + 9 * math.sin(r * 9)
    a = (a + 180) % 360 - 180
    if -135 <= a < -45:
        return 1
    if -45 <= a < 45:
        return 2
    if 45 <= a < 135:
        return 3
    return 4


class Grid:
    def __init__(self):
        self.cells = {}

    def key(self, x, y):
        return (int(x // GAP), int(y // GAP))

    def near(self, x, y, own, limit):
        kx, ky = self.key(x, y)
        for i in (-1, 0, 1):
            for j in (-1, 0, 1):
                for px, py, o in self.cells.get((kx + i, ky + j), ()):
                    if o != own and (px - x) ** 2 + (py - y) ** 2 < limit * limit:
                        return True
        return False

    def add(self, line, own):
        for x, y in line:
            self.cells.setdefault(self.key(x, y), []).append((x, y, own))


def trace(grid, sx, sy, own):
    def go(sign):
        x, y = sx, sy
        t = theta(x, y)
        prev = (math.cos(t) * sign, math.sin(t) * sign)
        out = []
        for _ in range(900):
            t = theta(x, y)
            dx, dy = math.cos(t), math.sin(t)
            if dx * prev[0] + dy * prev[1] < 0:
                dx, dy = -dx, -dy
            prev = (dx, dy)
            x, y = x + dx * STEP, y + dy * STEP
            z = complex(x, y)
            if (
                not inside(x, y)
                or grid.near(x, y, own, GAP * 0.6)
                or min(abs(z - CORE), abs(z - CORE2)) < 5
                or min(abs(z - DELTA), abs(z - DELTA2)) < 2.5
            ):
                break
            out.append((x, y))
        return out

    return list(reversed(go(-1))) + [(sx, sy)] + go(1)


def ridges():
    grid = Grid()
    mid = (CORE + CORE2) / 2
    seeds = [(mid.real, mid.imag)]
    for k in range(1, 60):
        for ux, uy in ((0, -1), (0, 1), (1, 0), (-1, 0), (0.7, 0.7), (-0.7, 0.7)):
            seeds.append((CORE.real + ux * k * GAP * 0.98, CORE.imag + uy * k * GAP * 0.98))
    seeds[1:] = sorted(seeds[1:], key=lambda p: abs(complex(*p) - CORE))
    lines = []
    for sx, sy in seeds:
        if not inside(sx, sy, 2) or grid.near(sx, sy, -1, GAP * 0.9):
            continue
        line = trace(grid, sx, sy, len(lines))
        xs = [p[0] for p in line]
        ys = [p[1] for p in line]
        if len(line) < 12 or (max(xs) - min(xs) < 16 and max(ys) - min(ys) < 16):
            continue
        if lines and max(abs(complex(*p) - mid) for p in line) < 16:
            continue
        lines.append(line)
        grid.add(line, len(lines) - 1)
    return lines


def pieces(lines):
    out = []
    for line in lines:
        cur, z = [line[0]], zone(*line[0])
        parts = []
        for p in line[1:]:
            zz = zone(*p)
            if zz != z and len(cur) > 5:
                parts.append((z, cur))
                cur, z = [cur[-1]], zz
            cur.append(p)
        parts.append((z, cur))
        for z, part in parts:
            if len(part) < 4:
                continue
            part = part[::3] + [part[-1]]
            d = "M" + " L".join(f"{x:.1f} {y:.1f}" for x, y in part)
            out.append({"z": z, "d": d})
    return out


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip().splitlines()[-1], file=sys.stderr)
        return 2
    data = pieces(ridges())
    text = (
        ".pragma library\n"
        "// Written by packaging/art/make-fingerprint.py (ADR 0325); do not edit.\n"
        f"// The print's box: {W} x {H}. Each piece: its zone (0 the middle, 1 the tip,\n"
        "// 2 the right, 3 the lower half, 4 the left) and its path.\n"
        f"var width = {W};\nvar height = {H};\n"
        "var pieces = [\n" + ",\n".join(json.dumps(p, separators=(", ", ": ")) for p in data) + "\n];\n"
    )
    with open(sys.argv[1], "w") as f:
        f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
