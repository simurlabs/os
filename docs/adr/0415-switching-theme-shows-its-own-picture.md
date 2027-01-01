# 0415. Switching theme shows the new theme's own picture

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0231 (the chosen picture over the theme's), ADR 0414 (a chosen picture is never covered)
- Builds on: ADR 0251 and 0404 (the Themes room), ADR 0405 (the wallpaper changer)

## Context

Saman, on real hardware, switched theme from his Gruvbox to his own
Tokyo Night (four pictures and a theme-wide `loop.mp4`). The desktop kept
Gruvbox's forest picture, and Tokyo Night's moving wallpaper did not
play. Choosing another Tokyo Night picture afterwards worked.

The desktop showed the picture kept in `appearance.json`
(`Appearance.wallpaper`) whenever there was one, else the theme's own
(`shell/bar/Wallpaper.qml`). Choosing a theme changed the theme and left
the kept picture as it was, in the shell (`Appearance.set`) and in
`simurvan appearance set` (`appearance_panel::changed`). So the Gruvbox
picture chosen earlier stayed the desktop's after the switch, and since
ADR 0414 plays the theme's film only over the theme's own picture, it was
shown still. The kept picture passed the whole-file check (`check_record`
asks only for a full path), so that check played no part.

## Decision

1. Choosing a theme other than the one showing lets go of the picture
   chosen before: the new theme's own picture shows, with its moving
   wallpaper when it has one. With By hour on, the theme showing is By
   hour's (Night at night), the same one the Themes room tries a theme
   against, so Enter keeps the picture the room showed (Greptile on
   #509). A picture chosen in the same change is kept, and choosing the
   theme showing (an earlier name of it too) keeps the picture. One rule
   in both languages, given the minute: `AppearanceLogic.changed` and
   `appearance_panel::changed`.
2. A picture in another theme's folder (`.../simurvan/themes/<name>/
   wallpapers/`, one's own themes' or the built-in ones') is never the
   desktop's, whatever the file still holds: a file kept from before this
   change, or a By hour swap. The theme's own picture shows instead
   (`AppearanceLogic.picture`, `Appearance.picture`). A picture of the
   theme worn, or one's own, still stays across restarts.
3. A theme tried in the Themes room shows its own picture, the one it
   will show once kept.
4. The desktop, the wallpaper changer's picture in use and the Display
   page's small picture all read `Appearance.picture`. Held by
   `tests/theme_switch_picture_test.sh` and the unit tests
   `choosing_another_theme_lets_go_of_the_picture` and
   `with_by_hour_on_the_theme_switched_from_is_the_one_showing`.

## Consequences

- After a switch the new theme's picture and film show at once; a
  picture kept from another theme is not shown and is replaced in the
  file the next time a picture is chosen.
- A picture of one's own chosen on one theme is let go when another
  theme is chosen; it is chosen again in the wallpaper changer.
