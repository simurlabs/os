# ADR 0346: One light at a time, and the keys' light is the pointer's

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0208 (the keys' ring and hints), ADR 0255 (where the keys are in the menu), ADR 0298 (glass), ADR 0299 (one glass that glides), ADR 0339, ADR 0340
- Changes: `shell/services/Ui.qml` (`pointerMoved`), `shell/services/Theme.qml` (`cursorFill`, `cursorEdge`), `shell/components/PointerWatch.qml` (new), `shell/components/Feel.qml` (`keyed`, `held`), `shell/components/GlideGlass.qml`, `AppTile`, `LiveTile`, `ListRow`, `ToolTile`, `AppRow`, `shell/launcher/Launcher.qml` (the results' highlight), `SystemRow`, `SysListView`, `FontsView`, `SymbolsView`, `ClipboardView`, `EmojiView`, `InstallView`, `KeyboardView`, `shell/panels/Panel.qml`, the Keyboard, Keys, Notifications, Sound, Display, Media and Wi-Fi pages, `shell/bar/Shelf.qml`, tests

## Context

Saman: a row the mouse lit stayed lit after he moved on with the keys, so
two rows shone at once; and the row the keys lit did not look like the
row the pointer lit: coming down from the top it showed a dark band.

Two causes. The pointer and the keys had no shared switch: `Ui.keysShown`
was set by a key but nothing cleared it while a panel stayed open, and no
hover look read it. And the keys' light was drawn in other colours than
the pointer's: `Theme.accentSoft`, an opaque dark tone in every dark
theme (night `#3A3324`), on System's rows, the lists and the tiles;
the accent's glass with a 55 % accent edge on Feel rows; and in the
menu's results a `Theme.raised` highlight with a 2 px accent ring that,
on a fresh list, glided down from the list's top, the dark band.

## Decision

- One switch. `Ui.keysShown` is set by any key that moves, as before, and
  cleared by a real pointer move: `Ui.pointerMoved(scenePosition)`, fed by
  a `PointerWatch` laid over the menu card, the panel card and the Shelf
  (a HoverHandler that takes nothing) and by every Feel row. It compares
  the pointer's place in the window, so a row sliding under a still
  pointer never takes the light from the keys. Opening a panel or the
  menu forgets the last place, so a card appearing under the pointer does
  not count as a move.
- Every hover look in a list, grid, row or tile is gated by
  `!Ui.keysShown`; the keys' cursor (Feel's `selected`) shows only while
  the keys have the light. A state that stays lit whatever has it (a row
  held open) is Feel's `held`.
- The keys' light is the pointer's light: `Theme.cursorFill` is
  `glassHover`, `cursorEdge` is `glassEdge`, Feel's sheen shows for both;
  no accent ring on tiles or Shelf tools, no accent line at a row's start.
- The menu's results highlight is that glass, steps aside while the
  pointer lights another row, and glides only once it stands on a row.

## Consequences

One light at a time everywhere the shell draws rows. The keys and the
pointer are told apart by which has the light, not by colour. The search
pill keeps its own focus edge (a field, not a row).

## Note: one key rule, every cursor gated (review on #405)

A child that accepts a key hides it from every ancestor, so no single
scope can see every navigation key. Every key handler in the shell calls
`Ui.key(event)` first instead: a moving key (arrows, Tab, Home, End, Page
Up and Down, and h, j, k, l where no text field takes them) sets
`Ui.keysShown`. It is one comparison per key press, with no timer and
nothing per frame, and `tests/shell_one_light_test.sh` fails any handler
that skips it. Every keyboard cursor fill (a list's chosen row, a chosen
cell, a focused tile or chip) shows only while `Ui.keysShown`, and every
hover look (fill, edge, text, opacity, scale, visibility) in the menu,
the panels and their parts only while it is false, so one light holds
after Down and a pointer move alike. A focused tool tile wears the
hover's glass and 1px glass edge, not an accent ring. Button and
IconButton also sit in windows outside the menu, so they report their own
real pointer moves.
