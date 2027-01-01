# 0412. A room opens with its pictures

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0410 (a closed room holds no picture)
- Builds on: ADR 0404 (the Themes room is one row of cards), ADR 0405 (the wallpaper changer is the same row), ADR 0407 (every room says its speed)

## Context

ADR 0410 let a closed room give back every picture and decode them again,
off the render thread, each time it opened; its record said the pictures
"arrive a moment later". Saman's rule for the switcher is that it never
shows a flash, a stale picture or an empty card. The offscreen frame test
(`tests/theme_switcher_keys_test.sh`, the real `PickerStage` and `CardRow`
under `qmltestrunner`) grabbed the first frame of a room opened again on
main at 4b0ea81d: the chosen card had no picture in it
(`test_11_a_room_opened_again_draws_its_pictures_on_the_first_frame`:
"first frame: tokyo-night shows its picture, never an empty card",
actual ""). The person saw a bare coloured card, then the picture fade in.

A second case broke it too: a room left after moving along the row (Esc,
or a click elsewhere) opens again on the one in use, not on the card it
was left on, so even a closed row that kept its pictures kept the wrong
ones.

## Decision

1. **A closed row rests on the one in use.** `PickerStage.restKey` (both
   rooms bind it to what is in use) seats the row there, nothing typed,
   whenever the stage is hidden, and again when what is in use changes
   while it is closed. So what the closed row holds is what its next
   first frame draws.
2. **A closed row keeps only that first frame** (`CardRow`):
   - the chosen card's picture, at the card's size
     (`keepsPicture: row.visible ? (…) : pos >= 0 && d === 0`);
   - a small copy (`glimpse`) of each other card that is on the screen at
     rest (`CardsLogic.onScreen`: one each side on a 16:9 screen, two on a
     wide one), decoded at the size the nearest cards are drawn
     (`Cards.scaleAt(1)`, 56%), so the copy is as sharp as the card
     drawn from it;
   - nothing else: every other picture is let go, as ADR 0410 decided.
     A card on the screen keeps the picture it has until its copy is
     ready, so a room opened again at once never finds neither
     (Greptile on #506).
3. **Opening adds nothing to the first frame.** The copies are made while
   the room is closed, asynchronously, and left as they are while it is
   open (a `Binding` active only while the row is hidden), so turning the
   row decodes no copy. The near cards' pictures decode again as before,
   off the render thread, behind their copies; a picture that arrives
   over its copy is whole at once, since a fade would show the bare card.
   A copy is drawn only while it is of the card's picture as it is now,
   and only until the picture itself is ready.
4. **No card is ever drawn bare, even opened at once.** If a card on the
   screen has neither its picture nor its copy ready as the room opens
   (what is in use changed a moment before, and its copies are still
   decoding), its copy is decoded then, on the thread that draws, before
   the first frame (`Card.drawNow`, from `begin` and as the row comes on
   the screen). Only in that case does opening wait on a picture, and
   only for a copy at 56%. A picture fade cut short by the room closing
   (an animator on a hidden row never lands) is put whole, so a room
   opened again never shows a picture at the start of a fade.

## Consequences

- Opened again, every card on the screen shows its picture on the first
  frame, in both rooms, with motion on or off. The first opening after
  the shell starts does too, once the list has been read.
- Memory a closed room holds, by arithmetic (ARGB, 4 bytes a pixel; not
  measured, since no bench opens a room): one picture at the card's size
  and two copies at 56%: 880x550 + 2 x 493x308, about 3.2 MB a room at
  1920x1080; 1760x1100 + 2 x 986x616, about 12.6 MB at 3840x2160. ADR
  0410 held none; before it, a room opened once held up to nine pictures
  at the card's size (some 17 MB at 1080p). The shell's idle memory
  stays held to its budget by ADR 0409's gate, which reads it with both
  rooms made and closed.
- The first frame times of both rooms are still said by the live speed
  check (ADR 0407) and held to its budget; this change moves no work into
  an ordinary opening (only the rare one of decision 4 decodes a copy).

## Tests

- `tests/theme_switcher_keys_test.sh`: `test_11` (a room opened again
  draws each card on the screen with its picture on its first frame,
  grabbed before the engine runs again; red on main's `CardRow`),
  `test_13` (left after moving and typing, the closed row rests on the
  one in use and opens with its pictures), `test_14` (what is in use
  changed while closed; with motion on, a picture arriving over its copy
  is whole at once), `test_12` (the same list read again as a room opens
  keeps every card and its picture), `test_10` (closed: only the chosen
  picture and the copies on the screen, a neighbour's picture let go
  once its copy is ready), `test_15` (kept another and opened again at
  once: the neighbours whose copies were not ready show their own
  pictures, new under other names so no copy of them can be ready),
  `test_17` (a fade cut short by closing, made longer than the test, is
  whole when the room opens again), `test_16` (what is in
  use changed while closed and the room opened at once: every card on
  the screen drawn with a picture).
- `tests/shell_themes_test.sh`: `CardsLogic.onScreen` (which cards are on
  the screen at 1920x1080, 3840x2160 and 3440x1440).
- `tests/closed_rooms_hold_nothing_test.sh`: the wiring and the record.
