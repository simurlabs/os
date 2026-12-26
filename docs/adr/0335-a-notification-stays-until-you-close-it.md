# ADR 0335: A notification stays until you close it

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0194 (notifications in the shell), ADR 0207 (calm and whole), ADR 0247 (no line around a surface), ADR 0185 (the window border), ADR 0190 (the shell's text is English)
- Amends: ADR 0194 (a card's time and its line), ADR 0247 (for the notification cards only)
- Changes: `shell/bar/Toasts.qml`, `shell/services/Notify.js` (`timeoutFor`, `rtl`, `decks`), `tests/shell_notifications_test.sh`

## Context

Saman, 2026-12-26: the card should be simple, clean and readable, with
everything in its place; it should stay until he closes it with a right
click; its close button should appear only when the pointer is on it; it
should have a border in keeping with the windows' borders; and a card in
any language, Persian or English, should look right.

Until now a card ran out after 5 to 12 s (a line along its edge counted
it down), so a code or a message that came while the person looked away
was gone from the corner before it was read; its close button was always
drawn; it had no edge at all (ADR 0247); and Persian words were set in
the Latin type, left-aligned when the card's text began with a Latin
word.

## Decision

1. **A card stays until it is closed**: a right click, its close button,
   its own action (or reply), or its sender closing it. No line counts
   it down. Only a card its sender marks transient (a passing note it
   asks not to be kept: a track change, a volume step) goes by itself,
   after the time ADR 0194 gave it, held while the pointer is on it.
   Three decks show at most (point 5), with the line for the rest; the
   corner is bounded to the screen by ADR 0336. The one other way a card
   goes: the history keeps a hundred rows, and a card whose row leaves it
   expires with it (point 7).
2. **The close button shows while the pointer is on the card**, fading
   in; its place is kept, so nothing moves.
3. **The windows' border.** The card's edge is the theme's inactive
   window colour at the window border's width (what Hyprland draws
   around a window without focus); it turns to the accent while the
   pointer is on the card, as a window taking focus does; red when
   critical. ADR 0247's "no line" stays for the other surfaces.
4. **Each language in its own direction and type.** The summary and the
   body are each read for their direction (`Notify.rtl`: the first
   letter decides; digits, the Persian and Arabic ones too, punctuation
   and marks do not; letters are classified by script, so Hindi and Thai
   read left to right): Persian,
   Arabic and Hebrew are written from the right in the Persian type
   (Vazirmatn) with a little more line height; everything else from the
   left in Inter. The app's name and the time stay where they are.

## Consequences

- The corner keeps what came until it is closed; the centre holds the
  rest, as before.
- Real renders at scale 1 (night) and 2 (porcelain), with a Persian and
  an English card, hovered and not, and a deck of four Telegram cards
  closed, opened under the pointer and shut again, with the bar at the
  bottom and on top, were reviewed.
- Not checked: real hardware; a sender that floods transient-less cards
  (the three-deck limit, the line for the rest and ADR 0336's bound hold
  the corner).
