# ADR 0348: The mouse lights rows again

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0346 (one light at a time), ADR 0298 (glass), ADR 0299 (one glass that glides)
- Changes: `shell/components/PointerWatch.qml`, `tests/shell_mouse_hover_test.sh` (new), `.github/workflows/ci.yml`

## Context

Saman: moving the mouse over the menu, a panel or the Shelf no longer
lit anything; only the keys showed a light.

ADR 0346 laid `PointerWatch` over the menu card, the panel card and the
Shelf as a child item on top of everything (`z: 1000000`) holding a
`HoverHandler`, to tell `Ui` where the pointer is. In Qt 6.8 a hover is
delivered from the topmost item down and stops at the first item that
takes it; a hovered `HoverHandler` takes it, whether or not `blocking`
is set. So the overlay was the only thing hovered: no `MouseArea`'s
`containsMouse` and no row's `HoverHandler` under it ever turned true.
The watch still cleared `Ui.keysShown`, so nothing was lit at all until
a key moved. Every list, grid, tile, switch, segmented control, picker,
Shelf tool and panel row sat under one of the three overlays, so all of
them lost the pointer's light at once.

## Decision

- `PointerWatch` is a `HoverHandler` itself, declared on the card, not an
  item laid over it. A handler on an ancestor receives every move over
  the card's children after they are hovered and takes nothing from
  them, so each row lights under the pointer as before ADR 0346, and the
  watch still reports the pointer's place in the window to
  `Ui.pointerMoved` (and its `moved` signal, for the Shelf). The three
  places that declare `PointerWatch {}` need no change.
- ADR 0346's rule stands: one lit item at a time. A key that moves hands
  the light to the keys and hides the pointer's; a real pointer move
  hands it back and hides the keys'; the keys' light is the pointer's
  glass.

## Consequences

The pointer lights every row, tile and control under it again, and the
keys and the pointer still share one switch. `tests/shell_mouse_hover_test.sh`
drives the real `PointerWatch`, the real `Feel` and the light switch
taken from `Ui.qml` with a real pointer (qmltestrunner, offscreen), and
fails if any item is stacked over a card with a hover.
