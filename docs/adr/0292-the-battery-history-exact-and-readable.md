# ADR 0292: The Battery history, exact and readable

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0277 (24 hours of history), ADR 0286 (the Battery panel, only what is needed), ADR 0290 (hairlines)
- Changes: ADR 0286 (the curve had no axes and no words, and was softened)
- Changes files: `shell/panels/pages/BatteryPage.qml`, `shell/services/Battery.js`; tests

## Context

Saman (2026-12-23, 21:20): the history must be much more beautiful and
exact. The curve of ADR 0286 was pretty but mute: no way to know when a
stretch happened or what the charge was then, and its readings were
softened, so it was not quite UPower's own. He approved (21:22): a smooth
curve with a soft fill, charging in green with a bolt, faint lines at
25, 50 and 75 % with the hours under it, the exact time and percent at
any point by mouse, drag or keys, a dot at now, the range switch, and a
hairline above the history so it stands apart.

## Decision

1. **A hairline above the history** (ADR 0290's `Hairline.qml`).
2. **Over the curve, one quiet line**: "Last 24 hours" (or 6) at the
   left and the range switch (`6h` / `24h`, the shared `Segmented`) at the
   right. Both ranges are cut from one 24 h read of UPower's
   `GetHistory`, so switching never waits; the new range fades in over
   `Theme.motionSlow`, and not at all with reduced motion.
3. **The curve runs through UPower's own readings** (monotone cubic, it
   never overshoots), no longer softened. It still ends at the charge the
   panel shows, in the accent on battery and green on power, each over a
   wash that fades to nothing.
4. **A small bolt** sits on the line in the middle of each stretch on
   power at least 32 px wide (under the line when it runs near the top).
5. **Faint dotted lines at 25, 50 and 75 %**, under everything; one that
   would sit next to the charge limit's own line (within 6 %) is left out.
6. **The hours under the curve** on the local clock: every 6 hours over a
   day, every 2 over six hours, on whole multiples (00:00, 06:00, ...);
   none near the edges, and "Now" at the end.
7. **Pointing reads a reading.** Hover or drag over the curve, or focus it
   with Tab and walk it with Left and Right (mirrored right to left, H
   and L too; Home and End jump to the first reading and now; Escape lets
   go; right to left as in Review below). The nearest real reading gets a fine line and a dot, now's dot
   quiets, and the line over the curve says it exactly: "Yesterday 22:10
   · 64%", with "On power" when it was. The same words are the graph's
   accessible description; its name is "Battery history, last N hours".
8. **The dot at now stays**, as in ADR 0286.

Nothing new is read or polled: the same one `busctl` call when the panel
opens and every five minutes while it is open.

## Review (#346)

- **A range with no readings keeps its switch.** The hairline and the
  line over the curve show whenever the 24 h read has any reading; when
  the range chosen has none they say "No readings in the last 6 hours"
  over the slim bar, and the switch is there to go back.
- **The readout reads the live clock** (the panel's minute clock), not the
  time of the last history read, so "Yesterday" is right just after
  midnight with the panel open.
- **Right to left follows the session** (`Ui.rightToLeft`, from
  `SIMURVAN_RTL=1`), not a mirroring no host turns on: time runs from
  right to left with now at the left edge; the drawing is mirrored, the
  hours and the pointer use one map (`Battery.pixelAt`, `Battery.shareAt`),
  Left and Right walk the way the curve runs, and the line over the curve
  mirrors with its switch.

## Consequences

- No speed claim is made; the drawing work per paint is the same curve
  plus three lines, a few bolts and at most one more dot.
- Tests: `tests/shell_battery_test.sh` (layout, keys, words, range,
  reduced motion) and `tests/shell_logic_test.sh` (`hourTicks`,
  `nearest`, `whenWords`, `readingLine`, `boltSpots`, `curveY`, the time
  on each reading).
