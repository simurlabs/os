# ADR 0353: The bar's clock, four formats and an exact middle

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0028 (one home for Simurvan files, three layers), ADR 0138 (English UI, the Persian date only in Tehran's zone), ADR 0282 (the bar's cells in three zones, dragged anywhere), ADR 0340 (the menu's Bar page), ADR 0344 (switches: Enter, Space or a click, no side arrows), ADR 0346 (one light)
- Changes: `shell/services/ClockFormat.js` (new), `shell/services/Clock.qml`, `shell/services/Layers.qml` (`write`, `flush`, `barUser`, `readState`, atomic writes), `shell/services/LayerWrite.js` (new), `shell/services/BarOrder.js` (`layout`'s `pin`), `shell/bar/Bar.qml` (the clock cell, the layout call), `shell/launcher/bar/BarView.qml` (two switches), `docs/CONFIG.md`, `tests/shell_bar_clock_test.sh` (new), `.github/workflows/ci.yml`

## Context

Saman asked for the clock in four formats, time only (14:05), time and
date (Mon 28 Dec 14:05), 24-hour and 12-hour with AM/PM, chosen both by a
middle click on the clock and by a setting, and kept across restarts.

He also saw the clock move: drag an icon next to it and the clock slid off
the bar's middle. The cause is in `BarOrder.layout`. The centre zone is a
list (ADR 0282: any cell can be dropped into it), and the layout centred
the zone's *total* width: `mid = (length - total.center) / 2`. An icon
dropped beside the clock, or only carried there (the trial order the bar
lays out while a cell is held), joined the centre zone and moved the
clock by half the icon's width, toward the side away from it (a 160 px
icon: 80 px). The clock's own width also varied with the minute in a
12-hour format (9:59 against 10:00), and with a format change.

## Decision

1. **Two choices, four formats.** Whether the date shows beside the time
   (`clock_date`, true or false) and how the hours run (`clock_hours`, 24
   or 12 with AM/PM). They are independent, so the menu has two switches
   and nothing has to name the four combinations. `ClockFormat.js` holds
   it all as plain functions, run by node in the test: the time (00:00 or
   12:00 AM at midnight, 12:00 or 12:00 PM at noon, the 24-hour hour
   padded, the 12-hour one not), the English date (`Mon 28 Dec`), the
   choice the merged bar section makes, the next one, and the user's layer
   with the choice in it. The bar keeps drawing the time and then the
   date, as it always has.
2. **The default does not change.** With neither key set, the choice comes
   from the keys that were there: the date shows unless `date` is
   `"none"`, the hours are 12 only when an older `clock` Qt format has AP.
   The shipped section (`HH:mm`, gregorian) is the date and 24 hours, as
   before. A hand-written `clock` format (seconds, say) is still drawn by
   `Qt.formatTime` until a choice is made, so no setup breaks. The new
   keys are not in the system layer: there they would outrank an older
   key in the user's own layer.
3. **A middle click cycles, one change per click**: date and 24 hours,
   24 hours alone, 12 hours alone, date and 12 hours, and back. The
   clock's tip says so.
4. **Kept in the user's layer (ADR 0028).** `Layers.write("bar", merge)`
   writes `~/.config/simurvan/bar.json` with every key the user already
   had plus the two choices (`merge` is `ClockFormat.saved`), in one
   atomic rename (`atomicWrites`), and updates the section at once so the
   bar changes on the click. The merge runs only once the user file's
   first read has ended (`LayerWrite.js`): a click made while the shell
   is still starting waits for it, so it can never replace the user's
   file with the two clock keys alone. An empty layer is assumed only when
   the file is not there (`FileViewError.FileNotFound`); a file that is
   there but is not a JSON object, or could not be read (denied, not a
   file), is never written over, with one warning: the user's words
   outrank a click. FileView makes `~/.config/simurvan` itself when it is
   missing, so nothing has to run before the write; a failed save is
   logged. This is the one place the shell writes the user layer; ADR
   0028's "only the user" holds for every other key, which the shell
   never changes (review on #413).
   While a write waits, the clock shows the choice made (`Clock.wanted`,
   `ClockFormat.current`) and the next click or switch moves on from it,
   so no click made at startup is lost; each write carries the whole
   choice, so the last one waiting is the one kept. It is let go once the
   layers show it (`ClockFormat.settle`; another layer finishing its own
   read leaves it) or the write is refused (`Layers.refused`).
5. **The clock's middle is the bar's middle.** `BarOrder.layout` takes a
   `pin`, and the bar passes `"clock"`. When the pin is in the centre
   zone, its own middle is placed on the bar's (whole pixels, so within
   half a pixel), the centre cells before it run back from it and the ones
   after it on from it. A cell dropped or carried beside the clock, the
   gap a held cell leaves, or the clock's own width changing therefore
   never moves it. The start and end zones still stop the centre: only
   when one side cannot fit in its half does the centre slide, and by as
   little as it must, because a clock a few pixels off the middle is better
   than a cell drawn over another. A clock moved to the start or end zone
   is an ordinary cell there.
6. **No jitter.** The time is drawn with tabular digits in the room of the
   widest form of its format (`00:00`, or the wider of `00:00 AM` and
   `00:00 PM`, measured with `TextMetrics`), so neither the clock nor the
   date beside it moves from one minute to the next.
7. **A minute timer.** Quickshell's `SystemClock` at `Minutes` precision
   ticks on each minute's boundary; there is no seconds timer.
8. **The menu's Bar page** has two switch rows under the picture, Show
   the date and 24-hour clock, `PanelRow`s that say Enabled or Disabled
   with a check (ADR 0344): Enter, Space or a click flips them, no side
   arrows, no key hints, a lit row is its soft fill (one light, ADR
   0346). Tab reaches them; Up and Down move between them, and Up from the
   first goes back to the picture, whose arrows still move the bar.

## Consequences

- The four formats are one click (or one switch) away and kept across
  restarts, and an older `bar.json` keeps working.
- The clock stays exactly on the bar's middle while icons are dragged
  next to it, unless a side holds more than half the bar.
- `tests/shell_bar_clock_test.sh` checks every format and edge, the cycle,
  the kept choice, the layout with a wider neighbour before and after the
  clock and while one is carried, and the wiring; it also runs the layout
  in a QML scene where PySide6 with QtGui is available.
