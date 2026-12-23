# ADR 0281: Icons sharp at fractional scales

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0267 (icons drawn into a 4x multisampled layer)
- Changes: new `shell/components/WindowRatio.qml`; `shell/components/Icon.qml`, `WifiIcon.qml`, `BatteryIcon.qml`, `BluetoothIcon.qml`, `SoundIcon.qml`, `SimurghMark.qml`; `tests/shell_icons_smooth_test.sh`

## Context

Saman (2026-12-23): the bar's icons look soft and low quality on his
Nitro 5, though the drawings themselves are good. His screen runs at
scale 1.25. ADR 0267 draws each icon into its own layer with 4x
multisampling and shows that layer with smoothing on. At 1.25 an icon of
13 or 18 units is 16.25 or 22.5 screen pixels and sits on a fractional
pixel; the smoothed layer is then resampled across pixel edges, a second
softening on top of the multisampled edge.

## Decision

Each Shape's layer is one texel for each pixel of its window
(`layer.textureSize` from the window's own ratio, `QsWindow`'s
`devicePixelRatio`, 1.25, read in the small `WindowRatio.qml` the
icons load by name so they stay plain Qt Quick for the draw test; not `Screen.devicePixelRatio`, which can say
2 for a window drawn at 1.25), and the icon's own size is rounded to
whole window pixels. Shown at its own size the layer is read texel for
texel (`layer.smooth` off); while a parent scales it (a press, the
bar's shrink) it is smoothed, so no row or column is skipped as it
moves. The edge keeps its 4x multisampled smoothing. At a whole scale
(1 or 2) nothing changes.

## Consequences

- Sharper icons at 1.25, 1.5 and every other fractional scale.
- An icon may move by less than one screen pixel to fall on the grid.
- In the sandbox (Mesa GL under headless sway at 1.25) the difference is
  small but visible (`docs/design/icons/bar-icons-125.png`, top before,
  bottom after); not yet seen on the Nitro 5's Intel GPU.
- `tests/shell_icons_smooth_test.sh` fails when a Shape's layer is
  smoothed again, sized from anything but the screen, or the icon's size
  is not whole screen pixels; `tests/shell_icons_draw_test.sh` still
  finds smooth edges on the GPU and in software.
