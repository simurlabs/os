# ADR 0270: The battery icon is the charge

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0190 (the bar's battery cell)
- Changes: `shell/components/BatteryIcon.qml`, `shell/bar/Bar.qml`, `shell/services/Status.qml`; `tests/shell_battery_test.sh`

## Context

Saman (2026-12-23), after the Wi-Fi fan and the speaker (ADR 0268,
0269): the battery needs a real overhaul, its icon and how it follows
the charge and the charger. It was a thin outline with a small bar and a
separate bolt beside it while charging (the cell grew wider), and the
charger showed only at the next 2 s read.

## Decision

1. **The charge to scale**: the body outlined, its whole inside faint
   and filled from the left to the exact percentage, with no minimum
   width, so every change of a percent moves it, 1% included.
2. **On the charger, a bolt in the middle**, by UPower's own power-source
   reading when its daemon answers (a laptop drawing more than its
   charger gives reads "discharging" while plugged in), else by the
   battery's state (charging, full, or held by a charge limit): cut out of the charge where they meet and solid over
   the empty part, so it reads at any level. The cell no longer grows.
3. **While charging, the charge and the bolt are green** (the theme's
   success); low and not charging, the whole icon is the danger ink, as
   before.
4. **The charger in or out shows at once**: UPower's onBattery change
   runs one `simurvan status` read, not waiting for the 2 s watch.
5. Smooth as every icon (ADR 0267).

## Consequences

- The level, the charger and charging read at a glance; the number stays
  where it was (low, charging, or the bar's full mode).
