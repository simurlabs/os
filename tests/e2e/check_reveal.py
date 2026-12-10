#!/usr/bin/env python3
"""Was a password shown with Tab hidden again after a wrong one?
check_reveal.py HIDDEN.png SHOWN.png AFTER.png

Audit LOGIN-TAB: on the login screen (shell/greeter/Hairline.qml, ADR
0072) Tab shows the password in gilt, for that attempt only. The guest
(iso-guest.sh, greeter_keys) types the same few characters three times on
its login screen, and the runner takes the screen each time:

  HIDDEN  typed: a saffron feather for each character, nothing readable
  SHOWN   then Tab: the characters in gilt, no feathers
  AFTER   then Return while shown, PAM refused it, and the same characters
          typed again: feathers again, never the characters

Only the field is compared: the band from just above the feathers to just
above the hairline, as wide as the longest hairline, where Zafaran.js
puts it (the bird above breathes, the hairline turns ember and back, the
words go under the line: none of it is in the band). A pixel differs when
a channel is more than DIFF apart. AFTER is the hidden field when it
differs from HIDDEN in at most SAME_SHARE of the pixels SHOWN differs from
HIDDEN in, and from SHOWN in at least APART_SHARE of them; SHOWN must
differ from HIDDEN in at least MIN_CHANGED pixels (Tab changed the field).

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
# The bird's image (make-boot-art.py), as Zafaran.js and check_splash.py.
BIRD_W, BIRD_H = 747, 719


def field_band(width, height):
    """(x0, y0, x1, y1): the feathers' and the shown password's band,
    Zafaran.js layout() at scale 1."""
    s = min(height * 0.34 / BIRD_H, width * 0.5 / BIRD_W)
    w = max(1, math.floor(BIRD_W * s))
    h = max(1, math.floor(BIRD_H * s))
    y = math.floor(height / 2 - h / 2 - height * 0.03)
    line_y = math.floor(y + h + height * 0.06)
    gap = math.floor(w * 0.05)
    fh = math.floor(max(12, w * 0.06))
    feather_y = math.floor(line_y - gap * 0.6 - fh)
    half = math.ceil(w * 1.1 / 2) + 2
    # The shown password sits on the feathers' foot and may rise a little
    # above them (its font is 0.95 of a feather's height, plus its line).
    top = max(0, feather_y - math.ceil(fh * 0.5))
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


def judge(hidden, shown, after):
    shots = [read_png(p) for p in (hidden, shown, after)]
    sizes = {(s[0], s[1]) for s in shots}
    if len(sizes) != 1:
        raise ValueError(f"the screens are not the same size: {sorted(sizes)}")
    w, h = sizes.pop()
    box = field_band(w, h)
    tab = changed(shots[0], shots[1], box)
    same = changed(shots[2], shots[0], box)
    apart = changed(shots[2], shots[1], box)
    found = (
        f"{w}x{h}, field band {box}: Tab changed {tab} pixels; "
        f"after the wrong password {same} differ from the hidden field, {apart} from the shown one"
    )
    if tab < MIN_CHANGED:
        return False, f"Tab did not show the password ({found})"
    if same > SAME_SHARE * tab or apart < APART_SHARE * tab:
        return False, f"the password shown with Tab was still shown after a wrong one ({found})"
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
