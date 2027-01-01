# 0404. The Themes room is one row of cards, found by typing; the wallpaper crossfades

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0251 (the Themes room), ADR 0231 (the theme's picture), ADR 0245 (made once, only shown), ADR 0363 (the moving wallpaper costs what it shows), ADR 0398 (a theme is a folder, followed live)
- Amends: ADR 0251 (what the room shows, where the accent and By hour are)

## Context

Saman, 2027-01-01, approving a look: the Themes room must be calmer and
cleaner than an audit's comparable system, with nothing on the screen but
the themes. The room of ADR 0251 showed a title, small desktop drawings,
the theme's description, "Yours" and "In use", the accents, By hour and
a line of key hints. Finding one theme among many meant walking the row.

Trying a theme on also showed a flaw in the desktop's picture: on every
change the old picture was dropped before the new one was decoded, so a
frame or more of the bare base colour showed between two pictures (a 4K
picture decodes for a while), and a picture that could not be read left
the colour with no word why.

## Decision

1. **One endless row of cards, and nothing else.** The desktop stays in
   view, veiled in the theme's base (0.6 dark, 0.5 light). Every theme is
   a card in one row across the middle of the screen. The chosen card is
   about half the screen: 880 by 550 on 1920 by 1080, 16:10, scaled with
   the screen and never taller than half of it (`CardsLogic.cardSize`).
   The others are 56%, 44% and 36% of it by their distance, dimmer the
   farther they are, with equal gaps as drawn; the row goes round. Cards
   are square with a hairline; the chosen one has a 2 px ring in the
   accent outside it. A thin strip of the theme's colours (base,
   surface, accent, turquoise, success, warning, danger) runs along the
   bottom of every card. Only the chosen card says its name, under it.
   There is no title, description, key hint, accent or By hour in the
   room.
2. **A card's picture.** The theme's preview when its folder has one:
   `preview.png`, `.jpg`, `.jpeg` or `.webp`, the name in any case, PNG
   first when there are several, a file and never a link
   (`simurvan_theme::preview_in`); else the theme's own picture.
   `theme list --json` gives it as `preview`, and each card's `colors`
   now carry the strip's turquoise, success, warning and danger. A
   preview of any of these endings travels with `theme install` with a
   picture's room. A changed preview is a new stamp (ADR 0398), so the
   room shows it at once. Pictures are decoded asynchronously at the
   card's size, not kept in the engine's cache, and only for the cards
   on or next to the screen.
3. **Typing finds a theme.** There is no search field. Letters typed keep
   the themes whose name on screen or folder's name holds them, folded
   as the menu's search folds (case, accents: "rose" finds Rosé Pine),
   best first; only when no name holds them together are the names that
   hold them in order kept ("tkn" finds Tokyo Night), so a few letters
   never bring in a row of near misses (`CardsLogic.filtered`). The best
   is chosen and tried on at once. What is typed shows centred above the
   row, only while something is. Backspace takes the last letter;
   Ctrl+Backspace all. Esc clears the letters first; a second Esc
   leaves and puts the theme in use back.
4. **The keys.** Left and Right turn the row and try the theme on (ADR
   0251's try-on, keep and put back are unchanged: `Themes.tryOn`,
   `Themes.keep`, `Themes.putBack`); H and L do the same while nothing
   is typed, and are letters once something is (a name that starts with
   H or L is found by any other part of it). Home and End, Enter keeps,
   a click chooses and tries, a double click keeps.
5. **The accent and By hour move to the Appearance page**, beside the
   theme: a row of accent squares (Left and Right, or a click) and a By
   hour switch, through `Themes.chooseAccent` and `Themes.toggleByHour`
   as before, so the rules of ADR 0251 for them hold.
6. **Shared parts.** `CardRow.qml` (the cards) and `PickerStage.qml`
   (the keys, the letters, the row) are components; the room says only
   what its items are, how each is found and shown, and what trying,
   keeping and putting back do. The wallpaper room uses the same parts.
7. **Motion on the render thread, nothing moved by layout.** A key turns
   the row: each card slides, scales and fades to its new place by
   XAnimator, ScaleAnimator and OpacityAnimator; the one that comes round
   from the far end is put there at once. A card the letters drop fades
   where it stands. Cards are made once per theme and never rebuilt by
   typing. No animator is started where it cannot land (reduced motion,
   a row not on the screen): the value is set at once, and opening the
   room puts every card in place first.
8. **The wallpaper crossfades.** `WallpaperPicture.qml` holds two
   pictures and uses them in turn: the one shown stays whole until the
   next one is decoded at the screen's size; the next then fades in over
   it in 150 ms (OpacityAnimator; 420 ms for the first picture, as the
   cover goes, ADR 0074) and the old one is let go. A picture asked for
   while another decodes takes its place; one asked for during a fade
   ends the fade first; going back to the picture shown drops the one
   decoding. No picture, or one that cannot be read (said in the log),
   fades to the theme's colour, never a stale picture. A new screen size
   decodes the picture again at that size the same way. With reduced
   motion, or while the moving wallpaper covers it (ADR 0363), each
   change is at once. No shader and no effect.
9. **Measured.** The room says its first frame (`PerfProbe "themes"`),
   and the live speed run opens it ten times in the headless compositor
   with the menu's budget (median 100 ms to the first frame, ADR 0266).

## Consequences

- A person sees the themes, large, and finds one by typing a few letters.
- Your own themes are no longer marked "Yours" in the room; they come
  after the built-in ones as before.
- The accent and By hour are one page away from the room (the
  Appearance page, which the room's key does not open).
- No frame of the bare colour between two pictures, on a theme tried on
  or a wallpaper changed; at most two pictures are decoded at once, one
  held afterwards.
- tests/theme_switcher_keys_test.sh drives the row by real keys and
  clicks; tests/wallpaper_crossfade_test.sh reads every frame of a
  change back from the screen; tests/shell_themes_test.sh runs
  CardsLogic.js under node and reads the wiring.
