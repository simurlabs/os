# 0251. The Themes room

- Status: proposed
- Date: 2026-12-20
- Builds on: 0195 (Appearance), 0231 (every theme an English name, its own picture), 0245 (the shell's own look), 0249

## Context

The theme was one section of Appearance among the window border, the gaps,
the text size and the wallpaper: ten small squares in the menu's card. A
theme changes the whole desktop, and a square cannot show that. Saman asked
for the theme to leave Appearance for a place of its own, reached by a key,
that is beautiful and new, and for a simple pattern so people who install
Simurvan can make their own themes and send them in a pull request.

## Decision

1. **A room of its own.** SUPER+SHIFT+T (actions.json `shell:themes`), the
   menu's Themes (Style) or the menu's theme tile opens the Themes room.
   The shell answers `themes` over IPC. It is one surface at a time: it
   closes the menu and a panel, and they close it.
2. **Every theme as a small desktop.** The desktop stays in view under a
   light veil of the base colour; across it, every theme is a small
   desktop in its own colours (its picture or base colour, two windows,
   the one in front edged in its accent, its bar), in one endless row. The
   theme tried stays in the middle, larger; its name, its few words, dark
   or light, and "In use" sit under it; under them the accents and By hour;
   under them the keys.
3. **Trying on.** Moving along the row (←→, H/L, Home/End, a click) tries
   the theme on the whole shell at once: Theme wears it, so the bar, the
   room and the wallpaper change in the same frame. A theme's shell
   colours are rendered once (`simurvan theme render quickshell`) and kept
   for the room's next visit; a key held down skips the themes between. The
   window border chosen in Appearance rides along. Enter (or a double
   click) keeps it through `simurvan appearance set --theme`, turning By
   hour off, like every other choice; Esc, a click on the veil, or any
   other surface opening puts the theme in use back. Open apps take
   a theme when it is kept, not while it is tried.
4. **The accent and By hour** move to the room: Tab (or ↓) reaches the
   accents, ←→ and Enter choose one; B turns By hour on and off.
5. **The themes come from the backend.** `simurvan theme list --json`
   gives every theme in the room's order with its name, display name, a
   few words (`description`, a new optional field in a theme file), dark
   or light, its picture's full path and the colours its card is drawn in.
   No list of themes is written in QML.
6. **Appearance keeps** the window border, the gaps, the menu and panel
   edge, the text size and the wallpaper; its live picture is drawn in the
   theme in use, and a row names the theme and opens the room.
7. **The look and motion** are the shell's: square outer corners, no blur,
   render-thread animators only (the room arrives as the menu does; a
   card's scale and the ring fade); the row jumps, no layout moves. Made
   once per screen and only shown, like the menu.

A pattern for people's own themes (a folder of their own, a command that
starts one, a guide for a pull request) follows in its own change.

## Consequences

- The theme is chosen where its effect is seen, before it is kept.
- A theme file may carry `description`; the built-in ten do.
- While a theme is tried, a panel or the menu cannot open over the room;
  opening one puts the theme in use back.
- With a chosen accent, a theme is tried in its own accent; the chosen
  accent returns when it is kept.
- `tests/shell_themes_test.sh` holds the room to this; `cli.rs` holds the
  list; `tests/shell_appearance_test.sh` reads the accents from the room.
