# ADR 0337: The screen is its own menu

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0254 (the layout drawn to scale), ADR 0287 (the Display panel, minimal), ADR 0317 (an external screen's own brightness)
- Revisits: ADR 0275 (no resolution or refresh choice), ADR 0287 (the map only with two or more screens; variable refresh as a row)
- Changes: `shell/panels/pages/DisplayPage.qml` (the card, `cardOpen`, `openCard`, `closeCard`, `setSize`, `setRate`, `answerAsk`, `sizes`), `shell/services/Display.js` (`sizeName`, `sizesOf`, `ratesOf`, `rateKey`, `rateLabel`, `modeFor`, `cardLine`), `shell/services/Ui.qml` (`askScreen`, `openScreen`), `shell/bar/Wallpaper.qml` (a right click), `tests/shell_display_test.sh`, `tests/shell_logic_test.sh`

## Context

The Display panel listed every setting of the chosen screen under the
map: on or off, brightness, main screen, a copy, text size, rotation,
variable refresh. With two screens the panel was long before anyone
asked for any of it, and a person who wanted a lower resolution for a
game or a projector had no way to choose one (ADR 0275 took the choice
away). People reach for a screen's settings from the screen itself: a
right click on it.

## Decision

1. **Closed, the panel is the screens and the light.** The map, the
   brightness and night light. The map now shows with one screen too,
   since its tile is where the screen's settings open; arranging still
   needs two.
2. **A screen's card.** A right click on a tile, a click on the tile
   already chosen, or Menu or Shift+F10 on the map opens that screen's
   card under the map, its notch pointing at the tile. It names the
   screen and says what it will be ("1440p · 120 Hz · 27 in"), then its
   settings in this order: Resolution, Refresh rate, Text size,
   Rotation, then (with two or more screens) Use this screen, its own
   Brightness, Shows. Esc, its x, or another click on the
   tile closes it. It takes the keyboard on its first row when it opens.
   By keyboard: Enter (when no change waits), Menu or Shift+F10 on the
   map opens it; Down and Tab walk its rows, Left and Right pick, Enter
   tries, Esc closes it and gives the keys back to the map.
8. **The main screen is chosen on the map.** Every screen's tile carries
   a round home mark at its top right corner, filled on the main one; a
   click on another's mark (or M on the map) makes it main and tries it at
   once, with the same keep or put back. The Main screen row is gone.
7. **Every choice on one line.** A chip is as wide as its word; when the
   words do not fit, the chips share the line and a long word is cut
   short. Rotation reads Normal, Right, Flipped, Left.
3. **A right click on a screen's empty desktop opens that screen's card.**
   Only the right button; every other click on the desktop stays the
   compositor's.
4. **Sizes by the names people use, and only the ones worth having.**
   4K, 5K, else the height and p (1440p, 1080p). The native size and the
   smaller ones of its shape (within 2 %), largest first, each name
   once, at most four; every shape when the native size is unknown.
   A size goes to its fastest rate and keeps its text size when that
   size shows it sharp, else the sharp one nearest it.
5. **Rates as whole Hz, at most three, fastest first;** 59.95 and 60 are
   one rate and the faster is kept.
6. **No variable refresh choice.** It is a detail most people never
   touch; a try keeps the screen's own setting.

Every change still goes through one try of the whole layout with the
15 second keep or put back (ADR 0254).

## Consequences

- The panel opens short; settings appear only for the screen asked for.
- A person can pick 1080p for a projector or a game, and back.
- Variable refresh is set only from the configuration now.

## Not checked

- On Hyprland itself: renders come from the sway harness with a fake
  `simurvan monitors list`; a real mode switch, and a right click on a
  real desktop under Hyprland, are unchecked.
