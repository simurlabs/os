# 0201. Battery, calm and whole

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Fourth panel of the redesign; Saman, 2026-12-16 18:30: build it very
  well, and nothing may get crowded. Follows ADR 0200.

## Context

The Battery panel showed the percent, ten cells and the power profile.
How much power the machine draws, the battery's health and cycles, and
stopping the charge early (which keeps a battery healthy longer) were
missing.

## Decision

1. The answer first: the percent, large; on its right the time left (or
   to full, or "Fully charged") and, quietly, "On battery · 9.4 W". One
   clear 8 px bar under it that eases to new values; green while charging,
   red at 15 percent or less.
2. Three rows only, chosen with Up and Down:
   - Power mode: Power saver, Balanced, Performance (Left and Right).
   - Stop charging at 80 percent (the battery's own end threshold), only
     where UPower says the battery supports it. Set through UPower's
     `EnableChargeThreshold`, which asks polkit; the shell never writes
     `/sys`. Busy while it changes, then "✓ Stops at 80%"; a refusal is
     said in red ("Not allowed"). When on, the bar marks where it stops.
   - Health: percent of the design capacity, with the cycle count. Enter
     opens three quiet lines (what it holds now in Wh, the power in or
     out, the model) and closes them again.
3. Numbers come from UPower (Quickshell's UPower service, and `busctl`
   for cycles and the charge limit, which Quickshell does not read); the
   status process still answers where UPower is missing.
4. ADR 0200 throughout: `components/PanelRow.qml` is the plain row with
   Feel, `say()`, and Left/Right held so the keyboard stays; the keys at
   the foot follow the chosen row; the keyboard never falls off the panel
   (KeyNavigation on a row could drop it on Left; it is not used).

## Consequences

- Watts, health, cycles and the charge limit are there without crowding:
  details stay closed until asked for.
- Measured headless (pixman, 11 runs each, `open battery` until the first
  pixel changes): 248 ms before, 231 ms after. Not real hardware.
- Previewed against a stand-in UPower and power-profiles-daemon on a
  private bus (on battery and charging), not a real battery; the polkit
  answer on a real machine is not verified.
- Tests: `tests/shell_battery_test.sh` (18 checks, 1 passes before).
