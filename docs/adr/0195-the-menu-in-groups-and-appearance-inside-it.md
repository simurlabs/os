# 0195. The menu in groups, and Appearance inside it

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Item 3 of the completeness list Saman approved on 2026-12-16; the look
  approved by Saman on 2026-12-16 (Appearance 16:27, the narrow grouped
  menu and its motion 16:41).

## Context

The Simurvan menu (ADR 0188) was a wide list of everything at once. The
theme could only be changed from the CLI, the accent and the windows'
border not at all, gaps only by editing look.lua, and there was no text
size or wallpaper choice. Hovered and selected rows carried an accent
edge at their start, which did not fit the rest of the shell.

## Decision

1. The menu is narrow (380 px) and opens on seven groups: Apps, Projects,
   Style, Setup, Switches, Tools, Session, each with a live word on the
   right (the theme, the network, quiet) and a chevron. Right or Enter
   opens a group, Left or Backspace goes back, Esc clears the field, then
   goes back, then closes; typing searches everything at once. The IPC
   `menu <group|appearance>` opens it there. Each group has an icon that
   fits it (brush, sliders, toggle, wrench).
2. Motion, all of it off with reduced motion: the desktop dims and darkens
   toward its edges, the card rises 18 px into place in 180 ms starting
   part of the way in (so the first frame after the key already shows the
   menu), one highlight glides from row to row, a group's rows come in
   12 ms apart from the side they lead to, and the card's size follows.
   Only opacity, position and the card's size move.
3. No row anywhere starts with an accent edge (menu, panels, toasts);
   unread notifications get a 6 px square before the title.
4. Appearance is a page of the menu (Style, or type a setting's name): a
   live small desktop on top, then Theme (Shab, Chini, Lajvard, By hour),
   Accent (the theme's own or six, each with a dark and a light shade
   that pass the contrast check on every built-in theme), Window border
   (1 to 3 px), Gaps (0, 4, 6, 12), Text (Small, Normal, Large) and
   Wallpaper (the theme's colour or a picture from Pictures/Wallpapers,
   Pictures or the system's). Every control is reached with Tab and
   chosen with the keys; corners stay square. It is built only while open.
5. `simurvan appearance get|set|tick` does the work. The choice lives in
   `~/.config/simurvan/appearance.json`; the theme, accent and border go
   out through `simurvan theme apply` (the rendered theme with the choice
   put on it, so every app and the lock screen follow); gaps are applied
   with `hyprctl eval` and kept in the page's own block of
   `~/.config/simurvan/look.lua`; the shell reads text size and wallpaper
   from the file, which it watches. By hour: the shell ticks the backend
   once a minute, which puts Chini on by day and Shab by night. Nothing
   opens a file, code or a terminal.

## Consequences

- Opening the menu, headless (sway, pixman, 15 runs, median from the key
  to the first changed frame): 135 to 161 ms before, 156 ms after with
  motion, 176 ms with reduced motion. Same order; the motion settles in
  well under half a second. Not measured on real hardware.
- A theme file created after the shell started is read when the page
  writes it (Theme.reread), not only on the next start.
- Tests: `tests/shell_appearance_test.sh` (fails on main: 2 of 17 pass),
  and in `simurvan-cli` the accent contrast, dress, by-hour, gaps, block
  and broken-file tests in `appearance_panel.rs`.
