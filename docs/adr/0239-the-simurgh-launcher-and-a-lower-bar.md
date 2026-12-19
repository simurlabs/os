# ADR 0239: The Simurgh launcher and a lower bar

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0187 (the bar: one square strip, the launcher at its left end), ADR 0191 (the bar on either edge), ADR 0036 (the shell on a software scene graph where the GPU's clients cannot draw)
- Changes: the bar's launcher is the Simurgh in the theme's accent instead of a square of it; the bar is 34 px tall instead of 40 (`height` in the bar section, every fallback the same); the ISO E2E desktop check counts the accent in the bar's whole band

## Context

Saman (2026-12-19): the bar's menu button should be Simurvan's logo, not
the square; and the bar a bit smaller.

## Decision

1. **The launcher is the Simurgh.** `components/SimurghMark.qml` fills the
   logo's bird (the slate plate left out) in a colour; the bar gives it
   `Theme.accent`, so it follows every theme, on a light wash of the
   accent when pointed at or while the menu is open. Its screen-reader
   name stays "Launcher", and its press, click and key are unchanged.
2. **A path, not an image.** The bird's outline is
   `components/SimurghMark.js`, generated from
   `docs/assets/simurgh/simurgh.svg` by `packaging/simurgh/mark.py` (the
   transform applied, fitted into a 100 x 100 box, two decimals; about
   30 KiB) and drawn with a Shape and PathSvg, as the shell's icons are
   (`Icon.qml`). An image recoloured by a shader effect draws nothing on a
   software scene graph, which the shell uses where its GPU cannot (ADR
   0036). It ships with the shell (`packaging/stage.sh` copies `shell/`
   whole, to `/usr/share/simurvan/shell`). `mark.py check` fails when the
   file is not the logo's bird; the logo's licence covers it
   (`docs/assets/simurgh/LICENSE`).
3. **34 px.** The system layer's bar section (`shell/settings/bar.json`)
   says `"height": 34`, and every fallback for it (the bar, its toasts,
   its tray, its cells, the panels) is 34; the OSD keeps 16 px clear of
   the bar at any height. The workspace squares (22 px) and the cells'
   contents fit as before.
4. **The ISO E2E's desktop check** (`tests/e2e/check_desktop.py`) held
   the row through the bar's middle to 20 px of the accent: the old
   square gave 40. The bird gives only a few pixels on that row, so the
   accent is counted in the bar's whole band, 40 px or more: the bird
   alone is 62 px at scale 1 as Qt Quick's Shape draws it (not
   antialiased, in the software and the OpenGL scene graph alike). The
   old frames still pass; a frame with the new bar
   (`tests/fixtures/shots/desktop-simurgh-bar.png`) passes, and the same
   with no accent left in its bar is refused.

## Consequences

- A person whose own `~/.config/simurvan/bar.json` sets `height` keeps it.
- Not checked: the bar in a running session (the new launcher was drawn
  by Qt's software renderer offscreen with the generated path, not in
  Quickshell; the fixture frame is that drawing put into an older real
  frame); the ISO E2E's desktop check on a real run.

## Tests

- `tests/shell_bar_test.sh`: the launcher is SimurghMark in the accent,
  named Launcher, no grid icon; the mark is a filled Shape from the
  generated path; `mark.py check`; the bar section's height and every
  fallback are 34; the OSD's gap follows the bar.
- `tests/pixel_checks_test.sh`: the 34 px Simurgh bar is the desktop; a
  bar with no accent is not.
