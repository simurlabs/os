# ADR 0345: The menu opens at once

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0245 (the menu's speed budget), ADR 0266 (one open budget), ADR 0312 (no process on open)
- Changes: `shell/launcher/Launcher.qml` (no reveal), `system/usr/share/simurvan/hypr/look.lua` (no fade of the menu's layer), `tests/menu_perf_test.sh`

## Context

The menu (SUPER+Space) opened with a visible delay. The window is already
made once per screen and never unmapped (ADR 0245), the open handler starts
no process (ADR 0312), and its script runs in 0 to 1 ms. Timed in the
headless preview (sway, pixman, 1920x1080, six frequent apps on the home
row), the first frame came about 40 ms after `Ui.launcherOpen` turned on,
but the menu only looked finished when its reveal ended: the card from 40%
opacity and 97% size and the full-screen dim from 0, in `motionSlow`
(200 ms). A full-screen fade repaints the whole screen on every frame, so
the reveal ended a median 331 ms (p95 402 ms) after the open on a warm menu
and 401 ms (p95 584 ms) on the first open. Under Hyprland, the menu's layer
(`simurvan-menu`) also had no `no_anim` rule, unlike the island, the rail,
the wallpaper and the cover, so Hyprland's own `layersIn` fade (160 ms in
look.lua) could run on top of it.

## Decision

The menu opens at once (Saman, 2026-12-27: "remove the menu's open
animation").

1. No reveal: the card and the dim are whole on the first frame after the
   key. There is no animation on open to wait for, with or without reduced
   motion.
2. Hyprland never fades the menu's layer in: `hl.layer_rule` with
   `no_anim` for `^simurvan-menu$`, as the island and rail already have.
3. Opening resets the body to home (after a search, or from All apps).
   That switch is set at once too: while an open resets the menu
   (`win.opening`, cleared on the next turn of the event loop) the body
   views' opacity Behaviors are off, so the first drawn frame is the
   settled menu from any view it was closed on. Moving between views once
   it is open still fades in `motionFast` (review on #404).
4. `tests/menu_perf_test.sh` holds all three.

## Measured (headless sway, pixman, 1920x1080)

The menu is settled when it is drawn: open to settled is open to the first
frame, from any view it was closed on (point 3). The table was measured
opening onto home.

| | before p50 / p95 | after p50 / p95 |
|---|---|---|
| open to settled, warm | 331 / 402 ms | 38 / 44 ms |
| open to settled, first open | 401 / 584 ms | 96 / 115 ms |
| key call (IPC) to settled, warm | 374 / 450 ms | 82 / 85 ms |

Before: 5 cold starts and 19 warm opens. After: 3 cold starts and 11 warm
opens.

## Consequences

- The menu is there as soon as it is drawn. Software rendering is not a
  GPU, and the Hyprland half (the layer fade) is not measured here; on a
  real machine the removed waits are the 200 ms reveal and Hyprland's
  160 ms layer fade.
- The first open is still slower than a warm one, because the first frame
  builds the card's scene graph. Keeping it warm is left for later.
- Closing is unchanged.
