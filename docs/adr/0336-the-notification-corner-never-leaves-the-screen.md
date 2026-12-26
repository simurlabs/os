# ADR 0336: The notification corner never leaves the screen

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0335 (a notification stays until you close it; decks)
- Changes: `shell/bar/Toasts.qml` (`order`, `reserve`, `deckRoom`, `fitted`, `spare`, `moreCount`, a deck's `layout`), `shell/services/Notify.js` (`deckLayout`, `drawnCount`, `lineReserve`, `rtlLetter`, `ltrLetter`), `docs/adr/0335-a-notification-stays-until-you-close-it.md` (two sentences), `tests/shell_notifications_test.sh`

## Context

ADR 0335 made cards stay and grouped them in decks, three decks at most.
Three decks of one or two tall cards can be taller than a small screen:
on a 1366 by 768 laptop, six cards of a long paragraph each pass the
window's top, the surface clips them, and no line says they are there.
Inside an open deck, the card being answered could be pushed past the
deck's room by another app's card growing, and be hidden while it had
the keys. And two marks were read as letters: the kana middle dot as a
left-to-right letter, a Syriac vowel mark as a right-to-left one.

## Decision

1. **The decks drawn are the ones that fit.** The lead goes first: the
   deck whose reply has the keys, else the open deck, else the one
   nearest the bar. It may take the whole window less the line's room,
   and is counted at its laid-out height, which never passes that room.
   The others follow from the bar outward while they fit at rest
   (`Notify.drawnCount`). The line's room is kept whenever decks wait
   past the three or the decks at their natural heights do not all fit
   (`Notify.lineReserve`), never from what is drawn. While a reply is
   being typed, no other deck opens, so the deck answered stays the lead. The decks past it are hidden and their
   cards counted in the line to the centre; they keep their delegates,
   so nothing in them is made again when they fit once more. The deck
   nearest the bar is always drawn. A deck's rest height never depends
   on any deck being open or drawn, so this never waits on itself.
2. **A deck never passes its room, open or at rest** (`Notify.deckLayout`,
   a pure function the tests run at every room from 40 to 900 px). A deck of two
   tall cards, or an open deck, shows the cards that fit its room
   (newest first) and the line "N more from <app> in Notifications" at
   its far end; a closed stack is always within it.
3. **The card being answered is always shown.** When it would fall past
   the room, the cards before it give way instead: it is drawn after the
   ones that still fit, and its field keeps the keys. A card taller than
   what the room leaves (only a reply on a very small screen) is cut to
   it and clips.
4. **Marks are not letters.** The Syriac vowel marks and superscript
   alaph, and the kana voicing marks and middle dot, decide no
   direction; the first real letter does.

## Consequences

- The corner is bounded by the screen at any size and any card length,
  with a line for whatever does not fit; nothing is clipped unseen.
- ADR 0335's text says three decks (not three cards) and names the
  history's limit as the one other way a card goes.
- Tests: `tests/shell_notifications_test.sh`: executable layout cases
  (all fit, a shrinking room, the kept reply, a kept reply taller than
  the room, one card taller than the room, closed, and a sweep of rooms
  with and without a reply that the deck never passes), drawn decks and
  the line's room, an app named __proto__, and the two marks.
- Real renders: six long cards from three apps at 1366 by 768 (night,
  scale 1): two decks drawn, "2 more in Notifications"; the deck scenes
  of ADR 0335 unchanged.
- Not checked: real hardware; typing a reply while another app's card
  grows (the logic is tested, the keys are not driven in the harness).
