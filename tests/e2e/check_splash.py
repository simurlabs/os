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
(ADR 0072) is the same picture with its field under the bird: the lock at
the field's left end and the eye at its right, where shell/greeter/
Zafaran.js puts them; the passphrase asked on the boot screen has the lock
and no eye (login_field). A screen with the eye is the login screen, never
the boot screen. Exit 0 when
at least one PNG shows it (its name is printed), 1 when none does, 2 when a
file cannot be read. Standard library only.
"""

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

    return shows_boot_screen(width, height, px) and login_field(width, height, px) != "greeter"


# The bird's image (make-boot-art.py, BIRD_H) and the field's place under
# it: Zafaran.js layout(), which simurvan.script follows too. Every size
# follows the bird's, so this holds at any screen size and scale.
BIRD_W, BIRD_H = 747, 719
# An icon's stroke is thin (1.75 units of 24, at 0.9 opacity): at 15 px
# its brightest pixels are saffron at about two thirds, rgb(167, 142, 89)
# on a 1280x800 screen (sway, 2026-12-09). The halo never reaches the
# icons' places: the boot screen alone is the night there, red 26.
FIELD_RED = 120
FIELD_GAP = 45
FIELD_MIN = 12


def field_layout(width, height):
    s = min(height * 0.34 / BIRD_H, width * 0.5 / BIRD_W)
    w = max(1, int(BIRD_W * s))
    h = max(1, int(BIRD_H * s))
    y = int(height / 2 - h / 2 - height * 0.03)
    icon = int(max(14, w * 0.055))
    gap = int(w * 0.05)
    line_max = w * 1.1
    line_y = int(y + h + height * 0.06)
    return {
        "icon": icon,
        "lock_x": int(width / 2 - line_max / 2 - gap - icon),
        "eye_x": int(width / 2 + line_max / 2 + gap),
        "icon_y": int(line_y - icon / 2),
        "line_y": line_y,
    }


def warm_in(px, width, height, x0, y0, x1, y1):
    n = 0
    for y in range(max(0, y0), min(height, y1)):
        for x in range(max(0, x0), min(width, x1)):
            p = px(x, y)
            if p[0] >= FIELD_RED and p[0] - p[2] >= FIELD_GAP:
                n += 1
    return n


def login_field(width, height, px):
    """The field under the bird: "greeter" when its eye is drawn (the login
    screen, ADR 0072), "passphrase" when only its lock is (the boot screen
    asking for the disk's passphrase), None when neither (the boot screen)."""
    f = field_layout(width, height)
    pad = max(2, f["icon"] // 3)

    def warm(x):
        return warm_in(px, width, height, x - pad, f["icon_y"] - pad, x + f["icon"] + pad, f["icon_y"] + f["icon"] + pad)

    if warm(f["eye_x"]) >= FIELD_MIN:
        return "greeter"
    if warm(f["lock_x"]) >= FIELD_MIN:
        return "passphrase"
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
