#!/usr/bin/env python3
"""Was a password shown with Tab hidden again after a wrong one?
check_reveal.py HIDDEN.png SHOWN.png AFTER.png

Audit LOGIN-TAB: on the login screen (shell/greeter/Hairline.qml, ADR
0072) Tab shows the password in gilt, for that attempt only. The guest
(iso-guest.sh, greeter_keys) types the same few characters three times on
its login screen, and the runner takes the screen each time:

  HIDDEN  typed: saffron dots, nothing readable
  SHOWN   then Tab: the characters in gilt, no dots
  AFTER   then Return while shown, PAM refused it, and the same characters
          typed again: the dots again, never the characters

Since ADR 0179 the field is a row of dots, one a character, so AFTER is
HIDDEN again; it is judged by what it shows all the same, as it was for
the wing of ADR 0081 whose pattern turned at every key.

Only the field is compared: the band from two dots over the dots' row to
just above the hairline, as wide as the hairline, where Zafaran.js puts
it (the bird above breathes, the hairline turns ember and back, the
words go under the line: none of it is in the band). A pixel differs when
a channel is more than DIFF apart. SHOWN must differ from HIDDEN in at
least MIN_CHANGED pixels (Tab changed the field) and show the characters:
at least MIN_GILT gilt pixels where HIDDEN has none. AFTER is the hidden
field when it differs from SHOWN in at least APART_SHARE of the pixels
SHOWN differs from HIDDEN in, is gilt in at most SAME_SHARE of the
characters' gilt pixels (SHOWN's gilt where HIDDEN is not), so the
characters are not there, and has at least LIT_SHARE of HIDDEN's saffron
pixels (the dots: the characters were typed again).

Exit 0 when it is so, 1 with what was found, 2 when a file is not a PNG
this reads or the three are not the same size. Standard library only.
"""

import math
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

DIFF = 48
MIN_CHANGED = 20
SAME_SHARE = 0.15
APART_SHARE = 0.5
# Gilt (the password shown) and saffron (a dot), Zafaran.js: a
# pixel is one of them when every channel is within NEAR of it (the two
# are 48 apart in blue, so no pixel is both).
GILT = (0xF0, 0xD7, 0x9C)
SAFFRON = (0xD9, 0xB6, 0x6C)
NEAR = 20
MIN_GILT = 10
LIT_SHARE = 0.4
# The bird's image (make-boot-art.py), as Zafaran.js and check_splash.py.
BIRD_W, BIRD_H = 747, 719


def field_band(width, height):
    """(x0, y0, x1, y1): the dots' and the shown password's band,
    Zafaran.js layout() at scale 1 (ADR 0179): from two dots over the
    dots' row (the shown password, 2 dots tall, is centred on it) to just
    over the hairline."""
    s = min(height * 0.34 / BIRD_H, width * 0.5 / BIRD_W)
    w = max(1, math.floor(BIRD_W * s))
    h = max(1, math.floor(BIRD_H * s))
    y = math.floor(height / 2 - h / 2 - height * 0.03)
    dot = max(6, math.floor(w * 0.026 + 0.5))
    dot_y = y + h + math.floor(h * 0.36 + 0.5)
    line_y = dot_y + math.floor(dot * 1.9 + 0.5)
    half = math.ceil(w * 0.66 / 2) + 2
    top = max(0, dot_y - 2 * dot)
    return max(0, width // 2 - half), top, min(width, width // 2 + half), line_y - 1


def changed(a, b, box):
    (w, h, bpp_a, rows_a), (_, _, bpp_b, rows_b) = a, b
    x0, y0, x1, y1 = box
    n = 0
    for y in range(y0, y1):
        ra, rb = rows_a[y], rows_b[y]
        for x in range(x0, x1):
            pa = ra[x * bpp_a : x * bpp_a + 3]
            pb = rb[x * bpp_b : x * bpp_b + 3]
            if max(abs(pa[k] - pb[k]) for k in range(3)) > DIFF:
                n += 1
    return n


def near(shot, colour, box):
    """The band's pixels within NEAR of colour, as a set of (x, y)."""
    w, h, bpp, rows = shot
    x0, y0, x1, y1 = box
    out = set()
    for y in range(y0, y1):
        r = rows[y]
        for x in range(x0, x1):
            p = r[x * bpp : x * bpp + 3]
            if all(abs(p[k] - colour[k]) <= NEAR for k in range(3)):
                out.add((x, y))
    return out


def judge(hidden, shown, after):
    shots = [read_png(p) for p in (hidden, shown, after)]
    sizes = {(s[0], s[1]) for s in shots}
    if len(sizes) != 1:
        raise ValueError(f"the screens are not the same size: {sorted(sizes)}")
    w, h = sizes.pop()
    box = field_band(w, h)
    tab = changed(shots[0], shots[1], box)
    apart = changed(shots[2], shots[1], box)
    # The characters: gilt in SHOWN where HIDDEN was not; shown again when
    # AFTER is gilt there.
    letters = near(shots[1], GILT, box) - near(shots[0], GILT, box)
    gilt_shown = len(letters)
    gilt_after = len(letters & near(shots[2], GILT, box))
    lit_hidden = len(near(shots[0], SAFFRON, box))
    lit_after = len(near(shots[2], SAFFRON, box))
    found = (
        f"{w}x{h}, field band {box}: Tab changed {tab} pixels, {gilt_shown} of them gilt characters; "
        f"after the wrong password {apart} differ from the shown one, {gilt_after} of those still gilt, "
        f"{lit_after} saffron (hidden: {lit_hidden})"
    )
    if tab < MIN_CHANGED or gilt_shown < MIN_GILT:
        return False, f"Tab did not show the password ({found})"
    if apart < APART_SHARE * tab or gilt_after > SAME_SHARE * gilt_shown:
        return False, f"the password shown with Tab was still shown after a wrong one ({found})"
    if lit_hidden == 0 or lit_after < LIT_SHARE * lit_hidden:
        return False, f"the field after the wrong password is not the password typed again ({found})"
    return True, found


def main():
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        ok, what = judge(*sys.argv[1:4])
    except (OSError, ValueError, zlib.error, IndexError) as e:
        print(f"check_reveal: {e}", file=sys.stderr)
        return 2
    print(f"{'hidden again' if ok else 'NOT hidden'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
