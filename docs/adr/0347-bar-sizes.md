# ADR 0347: The bar's sizes

- Status: proposed (2026-12-28)
- Deciders: Saman Shirdel

## Context

The panel spec Saman set for the bar: a 32 px bar (it was 34), 16 px
status icons in 40 x 32 px cells with no spacing between them, and a
hover that reads as a capsule. Beside the line icons the Bluetooth rune,
capped at the wide icons' row, read smaller than the rest.

## Decision

- The bar is 32 px tall (`settings/bar.json` and every fallback for
  `Layers.bar.height`). Icons stay 16 px (`Theme.barIcon`), cells 40 x 32,
  spacing 0.
- A cell's hover and open wash is a capsule: its corner is
  `Theme.radiusPill` clamped to half the cell's height, smoothed. No
  radius number is written in the cell.
- Bluetooth stays Simurvan's own rune. Fitted, its ink is
  `Theme.barGlyphTall` (15/16) of the icon box tall in every state, and
  its stem is moved by at most half a screen pixel onto a screen pixel's
  middle, so the upright stroke is crisp at any scale: the move is
  reckoned from the icon's place in its window and the window's own
  pixel ratio (1.25 at 125%), in `components/PixelSnap.js`.
- The sound icon is unchanged (ADR 0269, 0284).

## Consequences

- `tests/shell_bar_sizes_test.sh` checks the sizes (an icon-only cell
  40 x 32, neighbouring cells meeting with no gap through
  `BarOrder.layout`), the token, the Bluetooth height, and runs
  `PixelSnap.shift` with node at 100, 125, 150 and 200%; `shell_bar_icons_test.sh` measures the rune drawn
  (15/16 of the box, within 2 px at 32 px).
- `tests/no_foreign_os_names_test.sh` denies two more foreign names,
  written there only as hex.
