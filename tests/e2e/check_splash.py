#!/usr/bin/env python3
"""Did a screen show Simurvan's boot screen? check_splash.py PNG...

Simurvan's Plymouth theme (system/usr/share/simurvan/boot/plymouth/
simurvan.script, ADR 0070) fills the screen with Zafaran night, rgb(26, 29,
36), and draws only the Simurgh at its centre, in saffron and gilt light.
A screen shows it when its corners are the night, the middle holds saffron
light, and nothing outside the middle is drawn. The firmware and the
kernel console are black or carry text, the installer draws its title and
keys at the screen's edges, and the night alone is the console's colour 0
or an empty compositor (check_handoff.py's "night"). The login screen
(ADR 0072) is the same picture with its field under the bird: a saffron
hairline where shell/greeter/Zafaran.js puts it; the passphrase asked on
the boot screen draws the same field in the same place (login_field). The
pixels do not tell the two apart, by design (ADR 0072, 2026-12-10: the
Simurgh and one quiet field, nothing else): which one a screen is comes
from when it was taken, the guest's E2E-GREETER-READY on the serial line
(check_handoff.py, name_fields). Exit 0 when
at least one PNG shows it (its name is printed), 1 when none does, 2 when a
file cannot be read. Standard library only.
"""

import math
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402

NIGHT = (26, 29, 36)
SLACK = 4
# Outside the middle only the night, up to the halo's faint edge.
OUTSIDE = 24
# The middle: where the bird and its halo are drawn (a third of the
# screen's height, centred a little above the middle).
MIDDLE_X = (0.2, 0.8)
MIDDLE_Y = (0.12, 0.88)
# Saffron light: red well above blue (saffron rgb(217, 182, 108), gilt
# rgb(240, 215, 156)), which neither text nor the night is.
WARM_RED = 150
WARM_GAP = 60
WARM_MIN = 20
# Every 8th pixel each way, as check_handoff.py samples a screen.
STEP = 8


def near(px, want, slack):
    return all(abs(px[k] - want[k]) <= slack for k in range(3))


def is_boot_screen(path):
    width, height, bpp, rows = read_png(path)

    def px(x, y):
        return rows[y][x * bpp : x * bpp + 3]

    return shows_boot_screen(width, height, px)


# The bird's image (make-boot-art.py, BIRD_H) and the field's place under
# it: Zafaran.js layout(), which simurvan.script follows too. Every size
# follows the bird's but the dot's floor (FIELD_SCALES).
BIRD_W, BIRD_H = 747, 719
# The hairline is one saffron line (Plymouth draws it a little thicker on
# a large screen), still at 0.6 of saffron since ADR 0179 (Zafaran.js
# lineAlpha): rgb(133..139, 115..120, 76..79) along its middle on a
# 1280x800 screen (Qt's software renderer, 2026-12-16). The halo never
# reaches it: a few rows above and below are the night, red 26. The dots'
# row stands 1.9 dots over it, so the rows QUIET_ROWS under it are quiet.
FIELD_RED = 110
FIELD_GAP = 40
# Of the samples along the middle half of the line, at least this share is
# lit on the line's row, and at most QUIET_SHARE a few rows away.
LINE_SHARE = 0.5
QUIET_SHARE = 0.1
QUIET_ROWS = 5


def js_round(v):
    """JavaScript's Math.round (and the boot script's round): half up."""
    return int(math.floor(v + 0.5))


# The scales a login screen is drawn at (Hyprland's monitor scale: 1 on
# most screens, 2 where QEMU's qxl reports its screen, GPU E2E run
# 49664596940). The dot is at least 6 logical pixels (Zafaran.js), so the
# field's place in device pixels depends on the scale, unlike the bird's.
FIELD_SCALES = (1, 1.25, 1.5, 1.75, 2)


def field_layout(width, height, scale=1):
    """Zafaran.js layout() (ADR 0179), in device pixels for a screen of
    width x height device pixels drawn at `scale`: the dots' row 0.36 of
    the bird's height under it, the hairline 1.9 dots under the row, 0.66
    of the bird wide."""
    if scale != 1:
        f = field_layout(width / scale, height / scale)
        return {k: int(round(v * scale)) for k, v in f.items()}
    s = min(height * 0.34 / BIRD_H, width * 0.5 / BIRD_W)
    w = max(1, int(BIRD_W * s))
    h = max(1, int(BIRD_H * s))
    y = int(height / 2 - h / 2 - height * 0.03)
    dot = max(6, js_round(w * 0.026))
    dot_y = y + h + js_round(h * 0.36)
    return {
        "bird_bottom": y + h,
        "dot": dot,
        "dot_y": dot_y,
        "line_y": dot_y + js_round(dot * 1.9),
        "line_rest": js_round(w * 0.66),
    }


def wing_field_layout(width, height):
    """The hairline of the field before ADR 0179 (ADR 0072, 0081): 0.06 of
    the screen's height under the bird, lineRest 0.36 of the bird wide.
    Still read as a field, so the login bench (bench-x86_64.sh) can time a
    build from before ADR 0179 against one after it."""
    s = min(height * 0.34 / BIRD_H, width * 0.5 / BIRD_W)
    w = max(1, int(BIRD_W * s))
    h = max(1, int(BIRD_H * s))
    y = int(height / 2 - h / 2 - height * 0.03)
    return {"line_y": int(y + h + height * 0.06), "line_rest": w * 0.36}


def _lit(p):
    return p[0] >= FIELD_RED and p[0] - p[2] >= FIELD_GAP


def _row_share(px, width, height, y, x0, x1):
    if not 0 <= y < height:
        return 0.0
    xs = range(max(0, x0), min(width, x1))
    return sum(1 for x in xs if _lit(px(x, y))) / max(1, len(xs))


def login_field(width, height, px):
    """"field" when the field's hairline is drawn under the bird (the login
    screen, ADR 0072, or the boot screen asking for the disk's passphrase:
    the same field in the same place), None when it is not (the boot screen
    alone). Which of the two a field is, the pixels do not say: see
    check_handoff.py's name_fields."""
    layouts = [field_layout(width, height, k) for k in FIELD_SCALES]
    for f in layouts + [wing_field_layout(width, height)]:
        half = int(f["line_rest"] / 4)
        x0, x1 = width // 2 - half, width // 2 + half
        y = f["line_y"]
        on = max(_row_share(px, width, height, r, x0, x1) for r in range(y - 1, y + 3))
        off = max(_row_share(px, width, height, y + d, x0, x1) for d in (-QUIET_ROWS, QUIET_ROWS + 2))
        if on >= LINE_SHARE and off <= QUIET_SHARE:
            return "field"
    return None


def shows_boot_screen(width, height, px):
    """The test itself, on a screen given as px(x, y) -> (r, g, b): also
    used on the raw screens check_handoff.py sorts while the VM runs."""
    corners = [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)]
    if not all(near(px(x, y), NIGHT, SLACK) for x, y in corners):
        return False
    x0, x1 = int(width * MIDDLE_X[0]), int(width * MIDDLE_X[1])
    y0, y1 = int(height * MIDDLE_Y[0]), int(height * MIDDLE_Y[1])
    warm = 0
    for y in range(0, height, STEP):
        inside_y = y0 <= y < y1
        for x in range(0, width, STEP):
            p = px(x, y)
            if not (inside_y and x0 <= x < x1):
                if not near(p, NIGHT, OUTSIDE):
                    return False
            elif p[0] >= WARM_RED and p[0] - p[2] >= WARM_GAP:
                warm += 1
    return warm >= WARM_MIN


def main():
    if len(sys.argv) < 2:
        print("usage: check_splash.py PNG...", file=sys.stderr)
        return 2
    for path in sys.argv[1:]:
        try:
            if is_boot_screen(path):
                print(f"boot screen: {os.path.basename(path)}")
                return 0
        except (OSError, ValueError, zlib.error) as e:
            print(f"{path}: {e}", file=sys.stderr)
            return 2
    print(f"none of {len(sys.argv) - 1} screens shows Simurvan's boot screen")
    return 1


if __name__ == "__main__":
    sys.exit(main())
