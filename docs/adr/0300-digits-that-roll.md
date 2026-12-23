# ADR 0300: Digits that roll

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0299 (one glass that glides), ADR 0296 (the battery at a glance), ADR 0297 (the Wi-Fi panel at a glance), ADR 0245 (motion on the render thread)
- Changes files: `shell/components/RollingText.qml` (new), `shell/services/Theme.qml`, `shell/panels/pages/BatteryPage.qml`, `shell/panels/pages/WifiPage.qml`; test `tests/shell_rolling_test.sh` (in CI)

## Context

A reading that changes (the battery from 82 % to 81 %, a delay, a rate)
jumped to its new value: the eye sees that something changed, not what or
which way. Saman (2026-12-24, 03:10) asked for it to be built.

## Decision

`RollingText` shows a reading whose changed digits roll:

- When the text keeps its length, each digit that changed rolls to its new
  value: the new digit comes up from below when the number grew and down
  from above when it fell, as an odometer turns. Unchanged digits, units
  and signs stay still.
- A change of length, or of anything that is not a digit, is simply shown.
- Each digit rolls inside its own clipped slot, in tabular figures, so
  nothing moves sideways.
- Two `YAnimator`s per slot, on the render thread, in `Theme.roll`
  (240 ms, eased out); with reduced motion the new value is simply there.
- A screen reader reads the whole value (`Accessible.name`).

First used for the battery's big percent and the reading tiles of the
Battery and Wi-Fi panels.

## Consequences

- A change reads as a direction at a glance.
- Nothing is animated at rest; a slot only moves while its digit changes.
- `tests/shell_rolling_test.sh` holds the rules.
