# ADR 0267: Icons are drawn on every GPU

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Supersedes: ADR 0262 (the curve renderer)
- Changes: `shell/components/Icon.qml`, `SimurghMark.qml`, `WifiIcon.qml`; `tests/shell_icons_smooth_test.sh`, `tests/shell_icons_draw_test.sh`

## Context

ADR 0262 drew every icon with Qt's curve renderer to make its edges
smooth. Saman, after the update with it on the Acer Nitro 5 (Intel UHD
8086:9bc4, 2026-12-23): after a restart the Display icon and the
Simurgh on the bar are gone; the cells still answer a click. The same
icons drew under Mesa's software GL in CI, and drawing them with their
colour set after the first frame, or their size growing from 0 (as the
bar does), also drew there, so the fault is the curve renderer on that
driver and Qt, which CI cannot reach. Before ADR 0262 the geometry
renderer drew every icon on that machine, with hard edges.

## Decision

1. **Every Shape takes the geometry renderer**, the one that drew on
   every machine. The curve renderer is not used anywhere.
2. **Smooth by multisampling**: on the GPU each icon (its own item, at
   its own size) is drawn into a layer with 4x multisampling at the
   screen's pixels, so its edges are antialiased at any scale. A 16 px
   icon at scale 2 is a 32 x 32 layer, a few kilobytes.
3. **Under a software scene graph no layer**: QPainter already
   antialiases there (ADR 0036), and the live speed check runs there.
4. **Held by tests**: `tests/shell_icons_smooth_test.sh` reads the files
   (geometry renderer, the layer, never the curve renderer);
   `tests/shell_icons_draw_test.sh` draws the real components on Mesa's GL
   and in software and needs ink and antialiased edges in every cell.
   It now judges smoothness on the edge pixels, since a filled icon (ADR
   0268) has a solid inside; drawn without the layer on the GPU every
   cell has 0 partial edge pixels and fails.

## Consequences

- The Display icon and the Simurgh draw again, smooth.
- One small layer per icon on the GPU; nothing changes in software.
- Not yet seen on the Nitro 5 itself: Saman's next update is the check.
