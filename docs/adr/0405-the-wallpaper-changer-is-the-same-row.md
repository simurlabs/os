# 0405. The wallpaper changer is the Themes room's row, for pictures

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0404 (the Themes room is one row of cards), ADR 0195 (the Appearance page's wallpaper), ADR 0400 (built-in themes are folders, with their pictures), ADR 0196 (every key in actions.json)

## Context

Changing the desktop's picture meant opening the Appearance page and
stepping through one mixed list, one's own pictures and every theme's
pictures together, with no way to see them side by side or to find one
by name. The Themes room (ADR 0404) already has the look Saman approved:
one row of large cards over the veiled desktop, found by typing, tried
on by moving, kept with Enter.

## Decision

1. **SUPER+CTRL+Space opens the wallpaper changer** (`shell:wallpapers`
   in actions.json, so hypr/keys.lua binds it, the Keys panel and the
   menu show it, and `qs ipc call shell wallpapers` opens it). It is one
   room at a time with the Themes room and the Fingerprint room: either
   opening closes the other, and any other surface closes it.
2. **The same row, the same keys.** The room is `PickerStage` and
   `CardRow`, exactly as the Themes room: the chosen card about half the
   screen, smaller and dimmer neighbours, the row going round; letters
   typed filter with no box; Left and Right (H and L) try the picture on
   the desktop at once; Enter keeps it; Esc clears the letters, then puts
   the picture in use back. A card shows the picture itself and says its
   name and group under it; there is no palette strip.
3. **Two groups that never mix.** The theme on the desktop (the one the
   applied theme file names) gives its own pictures first: the picture
   it shows, even one its file names beside it or borrows from a
   built-in, then the rest of its folder's, in order, named for the
   theme; then one's own,
   ~/Pictures/Wallpapers then ~/Pictures, named Yours. A picture is in
   one group only, and once (`WallpaperCards.js`). For that,
   `simurvan theme list --json` gives each theme its `pictures`, and
   `simurvan appearance get` gives `own_pictures`, one's own only, beside
   the mixed `pictures` the Appearance page keeps using.
4. **What Enter keeps.** The picture the theme itself shows is kept as no
   choice, so the wallpaper follows the theme again from then on; any
   other picture is kept by its path (`appearance set --wallpaper`).
5. **Trying is the desktop's, not a copy.** The picture tried is
   `Ui.wallpaperTried`, which the desktop draws over the one kept, with
   the crossfade of ADR 0404. It is emptied however the room closes, so
   nothing tried outlives the room, and when its card goes while the
   room is open (a theme folder removed or renamed), as the Themes room
   does for a theme that went.

## Consequences

- One look and one set of keys for choosing a theme and a picture.
- The Appearance page's wallpaper list is unchanged.
- No pictures anywhere: the room says where to put some, in place of the
  row.
- Tests: `tests/wallpaper_changer_test.sh` (the cards' rules under node,
  the wiring), Rust tests for `own_pictures` and a card's `pictures`;
  the row and its keys stay tested by `tests/theme_switcher_keys_test.sh`.
