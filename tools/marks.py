#!/usr/bin/env python3
"""The Install page's one-colour marks (ADR 0365).

Reads every SVG under shell/assets/marks/{simple-icons,symbolic,glyph}/
(one <path> each, its viewBox and fill rule) and writes
shell/components/Marks.js: for each mark its path (every number apart,
every arc flag on its own), the box the path covers and its fill rule, so shell/components/Mark.qml fits the drawing
to its own box and fills it with one colour.

  tools/marks.py           write Marks.js
  tools/marks.py --check   fail when Marks.js is not what the SVGs make

No dependency beyond Python's standard library: the box is measured by
walking the path (lines exactly, curves and arcs by sampling).
"""
import math
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "shell", "assets", "marks")
OUT = os.path.join(ROOT, "shell", "components", "Marks.js")
# The folder a mark lives in, and the word its key starts with in
# apps.json's "icon".
KINDS = (("simple-icons", "mark"), ("symbolic", "symbolic"), ("glyph", "glyph"))

TOKEN = re.compile(r"[AaCcHhLlMmQqSsTtVvZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")
ARGS = {"M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0}


def points(d):
    """Every point the path passes through, curves sampled."""
    # Arc flags may be glued to what follows ("a1 1 0 011 1"): _flag_pair.
    toks = TOKEN.findall(d)
    i = 0
    cmd = None
    x = y = sx = sy = 0.0
    # The last control point and the kind of curve it belongs to ("C" or
    # "Q"): S reflects it only after C or S, T only after Q or T; after
    # anything else the current point is the first control point (SVG 1.1,
    # 8.3.6 and 8.3.7).
    cx = cy = None
    ck = None
    pts = []
    n = 24

    def num():
        nonlocal i
        v = float(toks[i])
        i += 1
        return v

    while i < len(toks):
        if re.fullmatch(r"[A-Za-z]", toks[i]):
            cmd = toks[i]
            i += 1
            if cmd in "Zz":
                x, y = sx, sy
                pts.append((x, y))
                cx = cy = ck = None
                continue
        if cmd is None:
            raise ValueError("path data does not start with a command")
        up = cmd.upper()
        rel = cmd.islower()
        ox, oy = (x, y) if rel else (0.0, 0.0)
        if up == "A":
            # Flags can be glued to the next number: split one token if so.
            rx, ry, rot = abs(num()), abs(num()), num()
            fa, fs = _flag_pair(toks, i)
            i = fa[1]
            large, sweep = fa[0], fs
            ex, ey = num() + ox, num() + oy
            pts.extend(_arc(x, y, rx, ry, rot, large, sweep, ex, ey, n))
            x, y = ex, ey
            cx = cy = ck = None
        elif up == "M":
            x, y = num() + ox, num() + oy
            sx, sy = x, y
            pts.append((x, y))
            cmd = "l" if rel else "L"
            cx = cy = ck = None
        elif up == "L":
            x, y = num() + ox, num() + oy
            pts.append((x, y))
            cx = cy = ck = None
        elif up == "H":
            x = num() + ox
            pts.append((x, y))
            cx = cy = ck = None
        elif up == "V":
            y = num() + oy
            pts.append((x, y))
            cx = cy = ck = None
        elif up in "CS":
            if up == "C":
                x1, y1 = num() + ox, num() + oy
            else:
                x1, y1 = (2 * x - cx, 2 * y - cy) if ck == "C" else (x, y)
            x2, y2 = num() + ox, num() + oy
            ex, ey = num() + ox, num() + oy
            for k in range(1, n + 1):
                t = k / n
                a, b, c, e = (1 - t) ** 3, 3 * (1 - t) ** 2 * t, 3 * (1 - t) * t * t, t ** 3
                pts.append((a * x + b * x1 + c * x2 + e * ex, a * y + b * y1 + c * y2 + e * ey))
            cx, cy, ck = x2, y2, "C"
            x, y = ex, ey
        elif up in "QT":
            if up == "Q":
                x1, y1 = num() + ox, num() + oy
            else:
                x1, y1 = (2 * x - cx, 2 * y - cy) if ck == "Q" else (x, y)
            ex, ey = num() + ox, num() + oy
            for k in range(1, n + 1):
                t = k / n
                a, b, c = (1 - t) ** 2, 2 * (1 - t) * t, t * t
                pts.append((a * x + b * x1 + c * ex, a * y + b * y1 + c * ey))
            cx, cy, ck = x1, y1, "Q"
            x, y = ex, ey
    return pts


def _flag_pair(toks, i):
    """Read the two arc flags at toks[i:], which may be glued ("01", "011.5")."""
    t = toks[i]
    if re.fullmatch(r"[01]", t):
        large = int(t)
        i += 1
        t2 = toks[i]
        if re.fullmatch(r"[01]", t2):
            return (large, i + 1), int(t2)
        # "1.5" after a lone flag: the sweep flag is its first digit.
        toks[i] = t2[1:]
        return (large, i), int(t2[0])
    # "011" or "01.5": first two characters are the flags.
    large, sweep = int(t[0]), int(t[1])
    rest = t[2:]
    if rest:
        toks[i] = rest
        return (large, i), sweep
    return (large, i + 1), sweep


def _arc(x1, y1, rx, ry, rot, large, sweep, x2, y2, n):
    if rx == 0 or ry == 0 or (x1 == x2 and y1 == y2):
        return [(x2, y2)]
    phi = math.radians(rot)
    cp, sp = math.cos(phi), math.sin(phi)
    dx, dy = (x1 - x2) / 2, (y1 - y2) / 2
    x1p, y1p = cp * dx + sp * dy, -sp * dx + cp * dy
    lam = (x1p / rx) ** 2 + (y1p / ry) ** 2
    if lam > 1:
        rx, ry = rx * math.sqrt(lam), ry * math.sqrt(lam)
    num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    co = math.sqrt(max(0.0, num / den)) * (-1 if large == sweep else 1)
    cxp, cyp = co * rx * y1p / ry, -co * ry * x1p / rx
    cx = cp * cxp - sp * cyp + (x1 + x2) / 2
    cy = sp * cxp + cp * cyp + (y1 + y2) / 2

    def ang(ux, uy, vx, vy):
        a = math.atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        return a

    t1 = ang(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    dt = ang((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if not sweep and dt > 0:
        dt -= 2 * math.pi
    elif sweep and dt < 0:
        dt += 2 * math.pi
    out = []
    for k in range(1, n + 1):
        t = t1 + dt * k / n
        ex, ey = rx * math.cos(t), ry * math.sin(t)
        out.append((cp * ex - sp * ey + cx, sp * ex + cp * ey + cy))
    return out


def spelt_out(d):
    """The path with every number apart and every arc flag a lone 0 or 1.

    Simple Icons writes arc flags glued to what follows ("a1 1 0 011 1"),
    which SVG allows but a path parser may read as one number; Marks.js
    never leaves that to the parser that draws it."""
    toks = TOKEN.findall(d)
    out = []
    i = 0
    cmd = None
    while i < len(toks):
        t = toks[i]
        if re.fullmatch(r"[A-Za-z]", t):
            cmd = t
            out.append(t)
            i += 1
            continue
        if cmd is None:
            raise ValueError("path data does not start with a command")
        if cmd in "Aa":
            out += toks[i:i + 3]
            i += 3
            (large, i), sweep = _flag_pair(toks, i)
            out += [str(large), str(sweep)]
            out += toks[i:i + 2]
            i += 2
        else:
            out.append(t)
            i += 1
    return " ".join(out)


def read(path):
    text = open(path, encoding="utf-8").read()
    ds = re.findall(r'<path\b[^>]*\bd="([^"]+)"', text)
    if len(ds) != 1:
        raise ValueError(f"{path}: one <path> wanted, found {len(ds)}")
    if re.search(r"<(?:g|circle|rect|ellipse|polygon|line|use)\b|transform=", text):
        raise ValueError(f"{path}: only one plain <path>, no groups, shapes or transforms")
    d = spelt_out(ds[0])
    evenodd = 'fill-rule="evenodd"' in text
    pts = points(d)
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    # + 0.0: never a "-0" in the output.
    box = [round(v, 3) + 0.0 for v in (min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))]
    return box, evenodd, d


def build():
    rows = []
    for folder, word in KINDS:
        base = os.path.join(ASSETS, folder)
        for name in sorted(os.listdir(base)) if os.path.isdir(base) else []:
            if name.endswith(".svg"):
                box, evenodd, d = read(os.path.join(base, name))
                rows.append((f"{word}:{name[:-4]}", box, evenodd, d))
    lines = [
        ".pragma library",
        "",
        "// The Install page's one-colour marks (ADR 0365), made by tools/marks.py",
        "// from shell/assets/marks/ (sources and licences in its NOTICE.md); do",
        "// not edit by hand. Each: [x, y, width, height] of the drawing, whether",
        "// it fills even-odd, and its path.",
        "",
        "var M = {",
    ]
    for key, box, evenodd, d in rows:
        b = ", ".join(f"{v:g}" for v in box)
        lines.append(f'    "{key}": [[{b}], {"true" if evenodd else "false"}, "{d}"],')
    lines += ["};", "", "function has(key) {", "    return M.hasOwnProperty(key);", "}", "",
              "function get(key) {", "    return M.hasOwnProperty(key) ? M[key] : null;", "}", ""]
    return "\n".join(lines)


def main():
    text = build()
    if "--check" in sys.argv[1:]:
        try:
            have = open(OUT, encoding="utf-8").read()
        except OSError:
            have = ""
        if have != text:
            print("shell/components/Marks.js is not what tools/marks.py makes from shell/assets/marks/", file=sys.stderr)
            return 1
        return 0
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
