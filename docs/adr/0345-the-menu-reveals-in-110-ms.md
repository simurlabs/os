# ADR 0345: The menu reveals in 110 ms, and the dim is set at once

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0245 (the menu's speed budget), ADR 0266 (one open budget), ADR 0312 (no process on open)
- Changes: `shell/launcher/Launcher.qml` (the reveal), `tests/menu_perf_test.sh`

## Context

The menu (SUPER+Space) opened with a visible delay. The window is already
made once per screen and never unmapped (ADR 0245), the open handler starts
no process (ADR 0312), and its script runs in 0 to 1 ms warm (4 to 6 ms on
the first open), timed in the headless preview with six frequent apps on the
home row. The first frame came 35 to 45 ms after `Ui.launcherOpen` turned
on (warm, software rendering). What the eye waits for is the reveal: it
animated the card from 40% opacity and 97% size and, beside it, the
full-screen dim from 0 to its tint, all in `motionSlow` (200 ms). A fade of
a full-screen rectangle dirties the whole screen on every frame of it, so
each frame of the reveal costs a full repaint; measured in the headless
preview (sway, pixman, 1920x1080), the reveal ended a median 331 ms (p95
402 ms) after the open on a warm menu and 401 ms (p95 584 ms) on the first
open.

## Decision

1. The reveal is the card's alone: opacity from 0.6 and scale from 0.98 to
   1, in `Theme.motionFast` (110 ms), on the render thread, on the shell's
   one curve. Reduced motion still shows it at once.
2. The dim (at most 22% of the theme's base) is set at once, with the card:
   no animation repaints the whole screen.
3. `tests/menu_perf_test.sh` holds both: the reveal's two animators in
   `motionFast`, none on the dim, no `dim.opacity` set by script.

## Measured (headless sway, pixman, 1920x1080; 5 cold starts, 19 warm opens)

| | before p50 / p95 | after p50 / p95 |
|---|---|---|
| open to first frame, first open | 92 / 149 ms | 92 / 99 ms |
| open to first frame, warm | 44 / 110 ms | 35 / 254 ms (one outlier) |
| open to reveal finished, first open | 401 / 584 ms | 301 / 307 ms |
| open to reveal finished, warm | 331 / 402 ms | 208 / 254 ms |
| IPC call to reveal finished, warm | 374 / 450 ms | 246 / 293 ms |

## Consequences

The menu is settled about 120 ms sooner in the preview. Software rendering
is not a GPU: on real hardware under Hyprland the frame cost is smaller and
the gain is mostly the shorter animation (200 ms to 110 ms). The first open
is still slower than a warm one (its first frame builds the card's scene
graph); keeping it warm is left for later. Hyprland's own `layersIn` fade on
the `simurvan-menu` layer was not measured here.
