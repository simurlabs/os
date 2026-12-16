#!/usr/bin/env bash
# The Calendar panel (ADR 0206), read from the file:
#  - the panel a square; first the chosen day's number large, weekday and
#    month beside it, how far it is from today;
#  - the month as bare numbers: no cell borders, other months' days
#    faint, today a square of accent, the chosen day a quiet fill;
#  - arrows move the chosen day and turn the month at its edge, Page Up
#    and Page Down turn a month, T comes back to today;
#  - the chosen day in words and how far it is;
#  - large, square day cells, always six weeks (the month a square);
#  - the Solar Hijri date only when the bar shows it; the month slides,
#    and nothing moves with reduced motion.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p)).read()
    except OSError:
        return ""
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

page = rd("shell/panels/pages/CalendarPage.qml")
ok("the chosen day's number comes first, large", "text: root.chosen.getDate()" in page and "56 * Appearance.textScale" in page)
ok("the days have no borders", "border.color" not in page and "border.width" not in page)
ok("other months' days stay, faint", "!day.inMonth ? Theme.border" in page)
ok("today is a square of accent, the chosen day a quiet fill", "day.isToday ? Theme.accent" in page and "day.isChosen ? Theme.raised" in page)
ok("no rounded corners", "radius" not in page)
ok("arrows move the chosen day by a day and a week", "byDays(-1)" in page and "byDays(7)" in page)
ok("crossing a month's edge turns the month", "function choose(d)" in page and "slide.restart()" in page)
ok("Page Up and Page Down turn a month", "Qt.Key_PageUp" in page and "byMonths(1)" in page)
ok("a month keeps the day, or its last day", "Math.min(chosen.getDate(), last)" in page)
ok("T comes back to today", "Qt.Key_T" in page and "choose(today)" in page)
ok("the chosen day is said with how far it is", "readonly property string distance" in page and '"Tomorrow"' in page and '"In " + words' in page)
ok("T is named at the foot only away from today", re.search(r'hints: root\.away \?', page) is not None)
ok("the Solar Hijri date only when the bar shows it", page.count("root.persian") >= 5 and 'Layers.bar.date === "jalali"' in page)
ok("the slide is still with reduced motion", "Theme.reducedMotion ? 1 : 0.2" in page and "Theme.reducedMotion ? 0 : 14 * root.turn" in page)
ok("always six weeks, so the month is the same square", "const weeks = 6;" in page)
ok("each day is a square tile", "width: grid.tile" in page and "height: grid.tile" in page and "Math.min(cellW, cellH)" in page)
panel = rd("shell/panels/Panel.qml")
ok("the panel is a square: as tall as it is wide", "implicitHeight: preferredWidth - 32" in page and "page.item.implicitHeight + 32" in panel)
ok("the panel is large", re.search(r"preferredWidth: (\d+)", page) is not None and int(re.search(r"preferredWidth: (\d+)", page).group(1)) >= 520)
ok("no hard-coded colours", not re.search(r'"#[0-9a-fA-F]{3,8}"', page))

print(f"shell calendar: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
