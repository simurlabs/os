# 0419. The rooms follow the mouse

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0404 (the row of cards), ADR 0416 (the wallpaper changer sets on Enter or a double click)
- Builds on: ADR 0346 (one light), ADR 0348 (a hover watched on the card, never over it), ADR 0413 (one window for both rooms)

## Context

Saman, 2027-01-01, on his machine: in the wallpaper changer one click
on a picture should set it, not a double click; and in both the Themes
room and the wallpaper changer, moving the mouse over the cards should
move the selection to the card under the pointer, exactly as the arrow
keys do: in the Themes room the same preview the arrows give, in the
changer only the selection (the desktop changes on a click or Enter).

One light at a time (ADR 0346): the keys and the pointer share the one
chosen card and its one ring. And the classic fault must not come back:
a card sliding under a still pointer, when the keys turn the row or
letters typed drop cards, or the room opening under the pointer, must
never take the selection.

## Decision

1. **The pointer chooses as a key does.** A `HoverHandler` on the row
   (`CardRow.qml`, on the row itself, taking nothing from the cards'
   clicks, ADR 0348) reports the pointer's place in the row. When it
   moved, the card under it (`childAt`) is chosen through the row's own
   `picked`, the path a click took: the stage turns the row to it and
   says `tried`. So the Themes room tries the theme on, as the arrows
   do, and the changer only chooses the card.
2. **Only the pointer's own moves count.** The row keeps where it last
   saw the pointer, in its own coordinates (`pointer`), and chooses only
   when the pointer is a pixel or more from there (`CardsLogic.moved`).
   A card sliding or scaling under a still pointer leaves the pointer
   where it was in the row, so it chooses nothing; the row forgets the
   place when it leaves the screen, so a room opened under the pointer
   only learns where it is and chooses nothing until it moves.
3. **One light.** There is no hover light of its own: the card under the
   pointer becomes the chosen card, with its one ring. A key then moves
   the choice on from it, and the pointer moved again takes it back.
4. **One click sets a picture in the changer.** `PickerStage.keepOnClick`
   (set by the wallpaper changer only) makes a click keep the card: the
   picture is set and the room closes. A double click there keeps it
   once. In the Themes room a click still chooses and a double click
   keeps. Enter still keeps, Esc still leaves with nothing changed, and
   arrows and letters still only choose.

## Consequences

- Both rooms take the mouse as they take the keys, with one chosen card.
- Held by `tests/theme_switcher_keys_test.sh` (the real `PickerStage`
  and `CardRow` under a real pointer: the pointer chooses and tries, a
  key moves on from it, a still pointer never chooses as the row turns,
  letters drop cards or the room opens, a click keeps where the room says
  so) and `tests/wallpaper_changer_enter_test.sh` (the wiring).
- Not checked here: the rooms on real hardware with a real mouse (the
  tests drive Qt's own pointer offscreen).
