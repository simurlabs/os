#!/usr/bin/env python3
"""Was the login screen drawn? check_greeter.py PNG [--text-login]

A screen QEMU took (screendump) is judged by its pixels, not by the
processes behind it (ADR 0036: on VMware the greeter ran and the screen was
black with a cursor):

  default       Simurvan's login screen (ADR 0072): the boot screen's
                picture, the Simurgh in saffron alone on Zafaran night
                (check_splash.shows_boot_screen: the corners the night, the
                bird's light in the middle, nothing drawn outside it), and
                under it the login field: its hairline drawn where
                shell/greeter/Zafaran.js puts it (check_splash.login_field).
                The boot screen alone is not it. The boot screen asking for
                the disk's passphrase draws the same field (ADR 0072,
                2026-12-10), so a screen is judged here only when its
                taker knows the login screen is up: the guest's own shot
                (shot greeter, from the running system, after the disk was
                opened), never a screen of the boot.
  --text-login  the text login on tty1 instead: mostly the console's
                black, with some light text on it.

Exit 0 when it is so, 1 with what was found, 2 when the file is not a PNG
this reads. Standard library only (check_shot_edge.read_png).
"""

import collections
import os
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_shot_edge import read_png  # noqa: E402
from check_splash import login_field, shows_boot_screen  # noqa: E402

STEP = 2  # every second pixel each way: plenty for fractions


def lum(p):
    return (299 * p[0] + 587 * p[1] + 114 * p[2]) // 1000


def pixels(w, h, bpp, rows):
    for y in range(0, h, STEP):
        row = rows[y]
        for x in range(0, w, STEP):
            yield tuple(row[x * bpp : x * bpp + 3])


def judge(path, text_login):
    w, h, bpp, rows = read_png(path)
    counts = collections.Counter(pixels(w, h, bpp, rows))
    total = sum(counts.values())
    top, top_n = counts.most_common(1)[0]
    frac = lambda pred: sum(n for p, n in counts.items() if pred(p)) / total  # noqa: E731
    light, dark = frac(lambda p: lum(p) >= 170), frac(lambda p: lum(p) < 110)
    black = frac(lambda p: lum(p) < 40)
    found = (
        f"{w}x{h}; most common rgb{top} {100 * top_n / total:.1f} %; "
        f"light {100 * light:.1f} %, dark {100 * dark:.2f} %, black {100 * black:.1f} %"
    )
    if text_login:
        ok = black >= 0.80 and light >= 0.0005
        return ok, f"text login: {found}"

    def px(x, y):
        return rows[y][x * bpp : x * bpp + 3]

    bird = shows_boot_screen(w, h, px)
    field = login_field(w, h, px)
    ok = top_n / total < 0.99 and bird and field == "field"
    return ok, (
        f"greeter: {found}; the Simurgh on the night: {'yes' if bird else 'no'}; "
        f"the login field: {'its hairline' if field else 'none'}"
    )


def main():
    args = sys.argv[1:]
    text_login = "--text-login" in args
    args = [a for a in args if a != "--text-login"]
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        ok, what = judge(args[0], text_login)
    except (OSError, ValueError, zlib.error, IndexError) as e:
        print(f"{args[0]}: {e}", file=sys.stderr)
        return 2
    print(f"{os.path.basename(args[0])}: {'drawn' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
