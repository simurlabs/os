# ADR 0286: The Battery panel: only what is needed, and beautiful

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Changes: ADR 0201, ADR 0215, ADR 0277 (the Battery panel's layout and words); ADR 0200 (its key hints row); every panel's `Segmented` (its look)
- Changes files: `shell/panels/pages/BatteryPage.qml`, `shell/services/Battery.js`, `shell/components/Segmented.qml`; tests

## Context

Saman (2026-12-23) asked for every panel to be redesigned, starting with
the Battery: much more minimal, only what a person needs, no details,
and at the same time a very beautiful graph and beautiful buttons. A
senior developer testing it must find nothing wrong.

The panel had grown: a large time, a line with the percent, clock and
watts, a bar, a graph with three labels, a line under the power mode, a
line under the charge choice, a Health row with cycles that opened a
table, and a row of key hints.

## Decision

1. **The answer.** The percent, large (40 px, the `%` in the accent, a
   bolt while charging). Beside it how long (`3h 34m left`, `Full in
   40m`, `Held at 80%`) and under that only the clock time (`Until
   17:02`, `Full at 18:40`, `80% at 18:10`). Low, the words to act
   (`Plug in soon`, `Plug in now`) take the place of how long, in red.
   No watts.
2. **The last day as one curve.** UPower's 24-hour history (ADR 0277) as
   a smooth curve: readings softened over their neighbours, drawn as a
   monotone cubic (Fritsch and Carlson) so a charge held at 80 % stays
   flat and never bulges above it; it always ends at the percent shown
   above it, at a dot with a soft halo. The line fades from the older
   hours to now and has a soft glow under it; on battery it wears the
   accent, on power green, each over a wash that fades to nothing. The
   stop line is faint and dashed. No axes and no words. Before UPower
   has a history, one slim bar with the stop mark.
3. **Two choices, no words under them.** The power mode (Saver, Balanced,
   Performance where the hardware has it, ADR 0261) and how far it
   charges (80 %, 100 % once, 100 %, ADR 0278). What a mode does stays
   for a screen reader. A change of the charge, or a refusal, is said
   under it for a moment.
4. **Health only when it matters**: one amber line when the battery holds
   less than 80 % of new (`Battery worn · holds 72% of new`). No cycles,
   no model, no capacity table.
5. **No title from the bar** (the percent is the title); `Battery` and
   its back arrow show only when the page was opened from another. **No
   key hints row**: the keys still work as before (ADR 0200).
6. **Buttons.** Every `Segmented` is a well with a hairline; the chosen
   option is a pill in the accent, a gentle gradient to a lighter accent,
   that glides to the next choice; its words and icon in the theme's
   base colour; the others brighten under the pointer. Chosen by the
   keyboard, the well takes the quiet accent fill, as before (no ring,
   ADR 0202).
   Right to left, the pill follows the mirrored options (ADR 0255).

## Consequences

- The panel says the same in about a third of the lines; the cycles
  read is gone.
- `Battery.js` loses `subline`, `healthWord` and `limitOptions` and
  gains `clockLine`, `wornLine`, `chargeOptions`, `modeOptions`,
  `withNow`, `soften` and `smoothSegments`, each tested in
  `tests/shell_logic_test.sh`; `tests/shell_battery_test.sh` holds the
  new layout.
- The Wi-Fi panel's and Appearance's choices wear the new buttons too.
