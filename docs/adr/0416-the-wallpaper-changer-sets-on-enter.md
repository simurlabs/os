# 0416. The wallpaper changer sets the desktop only on Enter

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0405 (the wallpaper changer tries a picture on the desktop), ADR 0413 (one window for both rooms)
- Builds on: ADR 0404 (the row of cards and its crossfade), ADR 0415 (the picture the desktop shows)

## Context

Saman, 2027-01-01: in the wallpaper changer (SUPER+CTRL+Space), moving
the selection must not change the desktop wallpaper. The desktop changes
only when he presses Enter (or chooses with the mouse); Esc closes with
nothing changed. This replaces ADR 0405's rule that moving along the row
tries each picture on the desktop at once, for the changer only.

ADR 0405 kept the picture tried in `Ui.wallpaperTried`, which the
desktop (`shell/bar/Wallpaper.qml`) drew over the one kept, and the room
emptied it however it closed and when the tried picture's card went
(`WallpaperCards.lost`).

## Decision

1. Moving along the changer's row (←→, H L, Home, End, letters typed, a
   click) only chooses a card; the big card shows its picture. The
   desktop is left as it is.
2. Enter, or a double click on a card, sets the chosen picture
   (`appearance set --wallpaper`, the theme's own picture kept as none as
   before) and closes the room. The desktop changes with its plain
   crossfade (`WallpaperPicture.changeFade`, 150 ms; at once with reduced
   motion), from the picture shown to the new one once decoded: never
   the colour between, never the old picture after.
3. Esc (or a click on the veil, or another surface opening) closes with
   nothing changed.
4. The trying state goes: `Ui.wallpaperTried`, the room's `onTried`, its
   put-back on close and on a card that went, and `WallpaperCards.lost`.
   The desktop draws `Appearance.picture` alone.
5. The Themes room is unchanged: moving along its row still tries a
   theme on, Enter keeps it, Esc puts the one in use back (ADR 0404).

## Consequences

- Browsing pictures costs the desktop nothing: no decode at screen size
  until a picture is set.
- The changer and the Themes room now differ on moving: the changer
  previews in its card, the Themes room on the whole shell.
- Held by `tests/wallpaper_changer_enter_test.sh` and
  `tests/wallpaper_changer_test.sh`.
