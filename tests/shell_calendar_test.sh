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

page = rd("shell/panels/calendar/CalendarPage.qml")
ok("the chosen day's number comes first, large", "text: root.chosen.getDate()" in page and "72 * root.k * Appearance.textScale" in page)
ok("the days have no borders", "border.color" not in page and "border.width" not in page)
ok("other months' days stay, faint", "!day.inMonth ? Theme.border" in page)
ok("today is a square of accent, the chosen day a quiet fill", "day.isToday ? Theme.accent" in page and "day.isChosen ? Theme.raised" in page)
# changed (ADR 0246): the day tiles are softly rounded inside the square panel, one size for all
ok("the day tiles share the shell's one inner corner", page.count("radius:") == 1 and "radius: Theme.radiusSmall" in page)
ok("arrows move the chosen day by a day and a week", "byDays(-1)" in page and "byDays(7)" in page)
ok("crossing a month's edge turns the month", "function choose(d)" in page and "slide.restart()" in page)
ok("Page Up and Page Down turn a month", "Qt.Key_PageUp" in page and "byMonths(1)" in page)
ok("a month keeps the day, or its last day", "Math.min(chosen.getDate(), last)" in page)
ok("T comes back to today", "Qt.Key_T" in page and "choose(today)" in page)
ok("the chosen day is said with how far it is", "readonly property string distance" in page and '"Tomorrow"' in page and '"In " + words' in page)
# changed (ADR 0367): no key-hint footer (Saman); T still works.
ok("no key hints at the foot; T still works", "KeyHints" not in page and "hints:" not in page and "Qt.Key_T" in page)
ok("the Solar Hijri date only when the bar shows it", page.count("root.persian") >= 5 and 'Layers.bar.date === "jalali"' in page)
ok("the slide is still with reduced motion", "Theme.reducedMotion ? 1 : 0.2" in page and "Theme.reducedMotion ? 0 : 14 * root.turn" in page)
ok("always six weeks, so the month is the same square", "const weeks = 6;" in page)
ok("each day is a square tile", "width: grid.tile" in page and "height: grid.tile" in page and "Math.min(cellW, cellH)" in page)
panel = rd("shell/panels/Panel.qml")
# changed (ADR 0246): the panel's margins are 18, so 36 between them
ok("the panel is a square: as tall as it is wide", "implicitHeight: preferredWidth - 36" in page and "page.item.implicitHeight + 36" in panel and "anchors.margins: 18" in panel)
ok("the panel is large: up to 820 px, never under 560", "readonly property int largest: 820" in page and "Math.max(560, Math.min(largest," in page)
ok("ADR 0216: it fits the screen's height above the bar", "Screen.height - 120" in page)
ok("ADR 0216: every day of the month is a visible square tile", "Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.32)" in page)
ok("ADR 0216: the numbers grow with the square", "Math.round(24 * Appearance.textScale)" in page and "Math.round(72 * root.k * Appearance.textScale)" in page)
ok("ADR 0216: the header, the arrows and the weekdays grow with the panel", "readonly property real k: preferredWidth / 600" in page and page.count("* root.k") >= 8 and "height: grid.head" in page)
ok("no hard-coded colours", not re.search(r'"#[0-9a-fA-F]{3,8}"', page))

# ADR 0216: the Solar Hijri days are real. Clock.toJalali, run with node,
# against fixed days (Nowruz in leap and common years, the end of the
# 31-day and 30-day months) and against the month lengths it gives over
# a hundred years: months 1-6 have 31 days, 7-11 have 30, Esfand 29 or 30.
import shutil, subprocess
clock = rd("shell/services/Clock.qml")
m = re.search(r"(    function toJalali\(gy, gm, gd\) \{.*?\n    \})", clock, re.S)
if m and shutil.which("node"):
    js = m.group(1) + r"""
const fixed = [[2024,3,19,"1402-12-29"],[2024,3,20,"1403-1-1"],[2025,3,20,"1403-12-30"],[2025,3,21,"1404-1-1"],
  [2026,3,20,"1404-12-29"],[2026,3,21,"1405-1-1"],[2026,9,22,"1405-6-31"],[2026,9,23,"1405-7-1"],
  [2027,3,20,"1405-12-29"],[2027,3,21,"1406-1-1"],[2026,12,17,"1405-9-26"]];
const bad = fixed.filter(f => toJalali(f[0], f[1], f[2]).join("-") !== f[3]).map(f => f.slice(0,3).join("-"));
const len = {};
for (let t = Date.UTC(1990, 0, 1); t <= Date.UTC(2090, 11, 31); t += 86400000) {
  const d = new Date(t), j = toJalali(d.getUTCFullYear(), d.getUTCMonth() + 1, d.getUTCDate());
  const k = j[0] + "-" + j[1]; len[k] = Math.max(len[k] || 0, j[2]);
}
for (const k of Object.keys(len)) {
  const [y, mo] = k.split("-").map(Number);
  if (y <= 1368 || y >= 1469) continue;
  const want = mo <= 6 ? [31] : mo <= 11 ? [30] : [29, 30];
  if (!want.includes(len[k])) bad.push(k + ":" + len[k]);
}
console.log(bad.join(","));
"""
    r = subprocess.run(["node", "-e", js], capture_output=True, text=True)
    ok("ADR 0216: Solar Hijri days are real (Nowruz, leap Esfand, month lengths 1990-2090)", r.returncode == 0 and r.stdout.strip() == "")
else:
    ok("ADR 0216: Solar Hijri days are real (toJalali found, node present)", False)

print(f"shell calendar: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
