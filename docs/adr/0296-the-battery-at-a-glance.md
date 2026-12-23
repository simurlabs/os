# ADR 0296: The battery at a glance

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0215, 0278, 0286, 0292 (the Battery panel), ADR 0295 (the panel's own icon)
- Changes files: `shell/panels/pages/BatteryPage.qml`, `shell/services/Battery.js`, `shell/components/Segmented.qml`, `shell/components/Icons.js`; tests `tests/shell_battery_test.sh`, `tests/shell_logic_test.sh`

## Context

Saman (2026-12-24, 00:06 to 00:28) showed a battery panel he finds calm and
clear and asked for one cleaner and more our own. Of the proposals he chose
the calm one, then asked for: a bar under the answer, green while charging;
the three charge choices as separate buttons; the battery's size beside
what it draws; and the four readings in one row, evenly spaced.

## Decision

1. **The charge as a slim bar** under the answer (6 px, full width), filled
   to the percent: the accent on battery, green whenever on power (also
   when charging has stopped at the limit), red when low; a fine notch
   where charging stops when a limit is set. It is the only bar: before
   UPower has a history, the history is hidden rather than drawn as a
   second bar (#350 review).
2. **Four readings in one row of equal tiles**, 8 px apart (the buttons'
   gap), each a small icon, the value and a quiet word, centred:
   - Drawing / Charging: UPower's rate, in watts (`wattsWords`).
   - Size: what the pack holds when full, in watt-hours (`whWords`).
   - Used 24 h: the sum of every fall between two readings off power over
     the last 24 hours of UPower's history (`usedOnBattery`).
   - Health: what the pack still holds of its first capacity.
   A reading the machine does not give is left out, and the others share
   the row.
3. **Separate buttons**: `Segmented` gains `apart`: no well behind the
   options, 8 px between them, each its own rounded button with a
   hairline, the chosen one filled with the accent. Used for the charge
   choices and the power mode.
4. **The history stands on a floor** (Saman, 2026-12-24): the wash under
   the curve is clear all the way down (55 % to 22 % of its colour, never
   fading to nothing) and ends on one solid line at 0 %.
5. A plain `battery` glyph joins `Icons.js` for the Size tile.

## Consequences

- The panel reads top to bottom: the answer, the charge, the readings, the
  history, the choices.
- No new data source: every reading is UPower's own.
