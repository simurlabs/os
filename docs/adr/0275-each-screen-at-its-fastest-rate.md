# ADR 0275: Each screen at its fastest rate; no resolution to pick

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0150 (`simurvan monitors apply`), ADR 0203 and ADR 0214 (the Display panel)
- Changes: `crates/simurvan-cli/src/machine.rs` (`faster_rate`, `Change.refresh`); `shell/panels/pages/DisplayPage.qml`; `tests/shell_display_test.sh`

## Context

Saman (2026-12-23): remove the resolution from the Display panel if the
system really finds the right one by itself, and make it the fastest and
best for each machine.

Hyprland starts each screen at the mode its EDID prefers. That is the
panel's native resolution, which is right, but on many fast laptop
panels and monitors the preferred timing is 60 Hz though 120, 144 or
165 Hz is offered at the same resolution. Hyprland's `highrr` takes the
fastest rate at any resolution (a 1080p mode at 120 Hz over a 4K one at
60 Hz), and `highres` the largest resolution at any rate (a 4096-wide
television mode at 24 Hz); neither is right on its own.

## Decision

1. **The resolution is the screen's own.** Nothing changes it: the
   preferred mode's resolution is kept.
2. **The rate is the fastest at that resolution.** `simurvan monitors
   apply`, which already runs when Hyprland starts, when a screen is
   plugged in and when the config is read again, now also raises a
   screen to the fastest rate its modes offer at the resolution it shows
   (`faster_rate`: one pass over `availableModes`, a rate less than half
   a hertz faster counts as the same). A screen the user has an
   `hl.monitor` rule for is never touched, as before (audit UI-2).
3. **The Display panel has no Resolution and no Refresh rate rows.** The
   line under the screen's name says both (`1920 × 1080 at 144 Hz`); the
   map's tiles say them too. Text size, rotation, mirroring, main screen,
   on/off and variable refresh stay.
4. Someone who needs another mode writes it in
   `~/.config/simurvan/monitors.lua`, which always wins.

## Consequences

- A 144 Hz laptop panel whose EDID prefers 60 Hz runs at 144 Hz from
  the first login, with no setting. Hyprland may draw its first frames
  at the preferred rate before `monitors apply` runs.
- A rate chosen with `hyprctl` by hand is raised again at the next
  reload or hot-plug, unless a rule in the user's file names the screen.
- Tests: `machine.rs` unit tests (fastest at its own resolution, a faster
  mode at another resolution not taken, the user's rule kept, malformed
  modes passed over); `tests/shell_display_test.sh` fails while the
  panel has a resolution or rate row.
