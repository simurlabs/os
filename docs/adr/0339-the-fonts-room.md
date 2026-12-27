# ADR 0339: The Fonts room

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0340 (the System tab), ADR 0342 (one Esc), ADR 0185 (radius from the theme)
- Changes: `crates/simurvan-cli/src/font_panel.rs` (new), `crates/simurvan-cli/src/main.rs` (`simurvan font`), `shell/launcher/FontsView.qml` and `shell/services/Fonts.qml` (new), `shell/launcher/Launcher.qml`, `shell/launcher/SystemView.qml` (the Fonts tile), tests

## Context

The interface font was Inter, fixed. Changing it meant writing a
fontconfig file by hand. A list of every installed family would offer
emoji, symbol, math and monospace fonts, condensed cuts and families with
no bold, none of which can write a menu, a bar and a window title.

## Decision

1. **A Fonts tile in System's Look section** opens the Fonts room, a page
   of the card; back from it is System. Its word is the interface font in
   use.
2. **One list, a tick for the system font.** The header is the name
   alone; under it one search and one list, each name drawn in its own
   face, a quiet New for a font installed since the room last looked, a
   tick on the interface font. Enter, Space (with no words) or a click
   sets it. No tabs, no preview card, no key hints, no accent line at a
   row's start; the lit row is a soft fill (Saman, 2026-12-27).
3. **Only fonts that can write the whole interface are offered.**
   `simurvan font list` asks fontconfig for the families that cover
   English (`:lang=en`) and keeps a family only when it is proportional
   (spacing below 100: the code font stays JetBrains Mono), not a colour,
   emoji, symbol or icon font (colour faces, and names with Symbol,
   Emoji, Icons, Awesome, Dingbats, Math), and has an upright Regular
   (weight 80) and an upright Bold (200, or 180) at normal width, so
   normal and strong text both draw. A family named for a cut of another
   (Display, Condensed, Narrow, Light, Thin...) is a variant, not a
   choice: one entry per family. The font in use always stays in the
   list, marked when it would not have been offered, so the tick never
   disappears. Why: a font that cannot write the whole interface is not
   offered.
4. **One fontconfig file.** `simurvan font set --interface F` (and
   `--mono F`) refuses a family not installed and writes
   `~/.config/fontconfig/conf.d/60-simurvan-fonts.conf` atomically
   (temp file and rename): sans-serif prefers the interface font, then
   Vazirmatn for Persian; monospace prefers the code font (JetBrains Mono
   by default), then Vazirmatn. The other kind keeps its value. Family
   names are XML-escaped.
5. **Read when opened, never polled.** The list is read each time the
   room opens; the families seen are kept in
   `~/.local/state/simurvan/fonts-seen` (atomically), and the first look
   marks nothing new.
6. **The keys.** Up and Down choose, round at the ends; letters search;
   Backspace with no words goes back; Esc closes the menu (ADR 0342).

## Consequences

- Programs that read fontconfig pick the new interface font when they
  next start; whether each running app follows live is not promised.
- A user's own fontconfig rules with a later number still win over ours.
- `fc-list` (fontconfig) was already a program the system has
  (`packaging/programs.tsv`); nothing new is installed.
