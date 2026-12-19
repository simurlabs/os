#!/usr/bin/env python3
"""Was the desktop drawn? check_desktop.py PNG

A screen QEMU took (screendump) after the login is judged by its pixels:
Hyprland running and the shell's layers listed say nothing about what
reached the screen (ADR 0036). With Simurvan's default theme (Porcelain):

  rail     the Project Rail's track (border #D6DCE8) near the left edge,
           centred on the height: 16 rows or more of it in one column
           there (Rail.qml: 8 px in, 6 px wide, 48 rows tall with one
           project, 18 of them its accent, at scale 1).
  island   the Context Island's surface (#FFFDF8): a band of 30 rows or
           more at the middle column, the lowest in the bottom fifth (Island.qml: 56 px
           tall, 14 px above the bottom, at scale 1), and the cobalt
           accent (#1D44C2) and its soft fill (#DCE6FB) along the row
           through its middle (the project pill, the workspace in use).
           Positions scale with the screen: QEMU's qxl-vga gives
           1024x768, where the shell is drawn larger (run 47102265032).
  colours  not 99 % or more one colour. The bare desktop is its
           background and the two shell surfaces: 97.0 % of it is the
           background (run 47088517012), so the 95 % the greeter is held
           to would refuse a desktop that drew right; 99 % still refuses a
           black, grey or background-only screen.

Since ADR 0186 and 0187 the default theme is Night and the island is the
bar: one square strip along the whole bottom edge (40 px at scale 1 then,
34 since ADR 0239, its surface #1A1D24 under a hairline), with the
saffron launcher (#D9B66C: a 40 px square then, the Simurgh since ADR
0239) at its left end, and the rail's track #323745. A
screen is the desktop when either the Night bar (with the rail) or the
Porcelain island above is on it: the real frames of before are kept as
fixtures and still read as drawn. Since ADR 0231 the default is Sunset:
the same bar in its colours (surface #21171C, border #3F2D35, gold
launcher #F5BC7A) over its picture, which is far from one colour.

  bar      a band of 30 rows or more of the bar's surface at the middle
           column, the lowest in the bottom fifth, and no more than a
           twelfth of the height (the bar is a strip, not the night of a
           desktop with nothing drawn on it); in that band, 40 px or
           more of the accent: the Simurgh launcher.

Since ADR 0239 the bar is 34 px at scale 1 and its launcher is the
Simurgh drawn in the accent, no longer a 40 px square of it: along the
row through the bar's middle the bird gives only a few pixels, so the
accent is counted in the bar's whole band. The bird alone is 62 px of it
at scale 1 as Qt Quick's Shape draws it (not antialiased, with the
software and the OpenGL scene graph alike;
tests/fixtures/shots/desktop-simurgh-bar.png), four times that at scale
2; the old square was 1600.

Exit 0 when it is so, 1 with what was found, 2 when the file is not a PNG
this reads. Standard library only (check_shot_edge.read_png).
"""

import collections
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

# Porcelain's island (before ADR 0187).
BORDER = (0xD6, 0xDC, 0xE8)
SURFACE = (0xFF, 0xFD, 0xF8)
ACCENT = (0x1D, 0x44, 0xC2)
ACCENT_SOFT = (0xDC, 0xE6, 0xFB)
# Night's bar (ADR 0186, 0187).
SHAB_BORDER = (0x32, 0x37, 0x45)
SHAB_SURFACE = (0x1A, 0x1D, 0x24)
SHAB_ACCENT = (0xD9, 0xB6, 0x6C)
# Sunset's bar (ADR 0231, the default since): the same strip in its own
# colours, over its picture.
SHAFAGH_BORDER = (0x3F, 0x2D, 0x35)
SHAFAGH_SURFACE = (0x21, 0x17, 0x1C)
SHAFAGH_ACCENT = (0xF5, 0xBC, 0x7A)
TOL = 12  # per channel: the GPU and software renderers round differently
# The rail's track and the island's surface are flat fills, drawn exactly
# by both: held closer, as a window's shadow beside the rail (224, 224,
# 228) and the desktop's background (246, 243, 236) are 10 and 12 away.
FLAT_TOL = 5
# The Night bar's surface is 39 rows at scale 1 and twice that where the
# shell is drawn at scale 2 (qxl-vga, 1024x768: 78 rows, GPU E2E on
# 506fa94); a window reaching into the bottom fifth is taller still.
SHAB_BAR_MAX = 84
# The accent in the bar's band at scale 1 (ADR 0239): see the docstring.
BAR_ACCENT = 40
MAX_ONE = 0.99
STEP = 2


def near(p, c, tol=TOL):
    return max(abs(p[k] - c[k]) for k in range(3)) <= tol


def judge(path):
    w, h, bpp, rows = read_png(path)
    porcelain = judge_with(w, h, bpp, rows, BORDER, SURFACE, ACCENT, ACCENT_SOFT)
    night = judge_with(w, h, bpp, rows, SHAB_BORDER, SHAB_SURFACE, SHAB_ACCENT, None)
    sunset = judge_with(w, h, bpp, rows, SHAFAGH_BORDER, SHAFAGH_SURFACE, SHAFAGH_ACCENT, None)
    for name, found in (("sunset bar: ", sunset), ("night bar: ", night), ("porcelain island: ", porcelain)):
        if found[0]:
            return True, name + found[1]
    return False, "sunset bar: " + sunset[1] + "; night bar: " + night[1] + "; porcelain island: " + porcelain[1]


def judge_with(w, h, bpp, rows, border, surface_c, accent_c, soft_c):
    px = lambda x, y: tuple(rows[y][x * bpp : x * bpp + 3])  # noqa: E731
    counts = collections.Counter(px(x, y) for y in range(0, h, STEP) for x in range(0, w, STEP))
    total = sum(counts.values())
    top, top_n = counts.most_common(1)[0]
    one = top_n / total

    # The rail: its track's colour in one column of the strip near the
    # left edge, around the middle of the height. 30 rows of 800 on the
    # bare desktop at scale 1 (48 tall, 18 of them the accent of the
    # project in use); more where the shell is drawn larger.
    strip = range(2, max(16, min(w // 16, 64)))
    rail = max(sum(1 for y in range(h // 4, h - h // 4) if near(px(x, y), border, FLAT_TOL)) for x in strip)
    # The island: its surface down the middle column, in the bottom fifth
    # (56 px tall, 14 px above the bottom at scale 1); then the accents
    # along the row through its middle.
    # A row is the island's when its surface is at the middle column or
    # beside it (the workspace dots sit on the middle column at some
    # widths: run 47231049804, 1280x800, dot rows 754 to 760). Only the
    # lowest band of such rows is the island: a window that reaches into
    # the bottom fifth is a band of its own above it, apart by the
    # desktop's background, and Nautilus' view (252, 252, 252) is within
    # FLAT_TOL of the surface (run 47231049804, caught as it opened:
    # 640 to 713, then the island 731 to 784).
    cx = w // 2
    near_cx = range(max(0, cx - w // 64), min(w, cx + w // 64 + 1))
    band = []
    for y in range(h - 1, h - h // 5 - 1, -1):
        if any(near(px(x, y), surface_c, FLAT_TOL) for x in near_cx):
            band.append(y)
        elif band:
            break
    surface = len(band)
    mid = band[len(band) // 2] if band else h - 42
    if soft_c is None:
        # The bar: the whole row (its launcher is at the left end).
        row = [px(x, mid) for x in range(w)]
    else:
        row = [px(x, mid) for x in range(max(0, cx - w * 35 // 100), min(w, cx + w * 35 // 100))]
    accent = sum(1 for p in row if near(p, accent_c))
    soft = sum(1 for p in row if soft_c is not None and near(p, soft_c))
    # The bar's accent in its whole band (ADR 0239): the Simurgh launcher
    # and the workspace in use.
    band_accent = sum(1 for y in band for x in range(w) if near(px(x, y), accent_c)) if soft_c is None else 0

    rail_ok = rail >= 16
    if soft_c is None:
        island_ok = 30 <= surface <= max(h // 12, SHAB_BAR_MAX) and band_accent >= BAR_ACCENT
    else:
        island_ok = surface >= 30 and accent >= 4 and soft >= 20
    ok = one < MAX_ONE and rail_ok and island_ok
    return ok, (
        f"desktop: {w}x{h}; most common rgb{top} {100 * one:.1f} %; "
        f"rail {rail} rows of its track; island surface {surface} rows of its middle column, "
        f"{accent} px accent and {soft} px soft accent along it"
        + (f", {band_accent} px accent in the bar" if soft_c is None else "")
    )


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        ok, what = judge(sys.argv[1])
    except (OSError, ValueError, zlib.error, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    print(f"{os.path.basename(sys.argv[1])}: {'drawn' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
