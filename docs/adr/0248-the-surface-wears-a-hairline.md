# ADR 0248: The shell's surface wears a hairline

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Changes: ADR 0245 (the Simurvan shell's own look) point "no line around it", for the menu's card and every panel (ADR 0246)

## Context

ADR 0245 drew the menu's card, and ADR 0246 every panel, with no line
around them: a square opaque surface and one soft shadow. On 2026-12-20,
after seeing the merged menu and panels, Saman asked for a border on the
new panels and the menu.

## Decision

`Surface` draws the theme's own hairline around its edge: the theme's
`border` colour at its `border_width` (1 px on every shipped theme). The
line is drawn over the surface's content, so a filled strip at its edge
(the menu's tab strip) never hides it. The outer corners stay square, the
shadow stays as it was, and nothing else changes: the on-screen levels and
the notifications keep no line (ADR 0247).

## Consequences

- The menu, every panel and the tray's menu show a 1 px edge in the
  theme's border colour, on dark and light themes alike.
- It costs one more rectangle per open surface, no animation.
- Not checked: a GPU, a real screen, a real session or real hardware.

## Tests

- `tests/menu_perf_test.sh`: the shell's surface is square on every theme
  and edged by the theme's border colour at its width.
