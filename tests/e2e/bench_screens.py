#!/usr/bin/env python3
"""The login bench's two screen times (bench-x86_64.sh), from one boot's
watch (qmp_shots.py QMP_WATCH: QEMU's screen every 0.1 s from the VM's
start, each sorted by check_handoff.py's kinds, the "typed" mark when the
password and Return were typed):

  screen_greeter=MS  the VM's start -> the first screen that is the login
                     screen's picture (kind "greeter")
  screen_desktop=MS  Return typed -> the first light screen after it (the
                     desktop through the cover's fade, check_handoff's
                     LIGHT, as its --login judge reads "desktop first seen")

"-" for a time the watch does not hold. Prints one line; exit 0, or 2 when
the TSV cannot be read.

  bench_screens.py TSV
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_handoff import LIGHT, TYPED, lum, mark, read_tsv_means  # noqa: E402


def times(rows, marks):
    """(screen_greeter ms or None, screen_desktop ms or None)."""
    greeter = next((t for t, k, _ in rows if k == "greeter"), None)
    typed = mark(marks, TYPED)
    desktop = None
    if typed is not None:
        desktop = next((t - typed[0] for t, _, m in rows if t >= typed[0] and lum(m) >= LIGHT), None)
    ms = lambda s: None if s is None else round(s * 1000)  # noqa: E731
    return ms(greeter), ms(desktop)


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        rows, marks = read_tsv_means(sys.argv[1])
    except (OSError, ValueError, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    g, d = times(rows, marks)
    print(f"screen_greeter={'-' if g is None else g} screen_desktop={'-' if d is None else d}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
