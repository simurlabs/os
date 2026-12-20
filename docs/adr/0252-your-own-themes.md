# 0252. Your own themes

- Status: proposed
- Date: 2026-12-20
- Builds on: 0231 (every theme an English name, its own picture), 0251 (the Themes room)

## Context

Saman wants people who install Simurvan to make the themes they like,
simply, and to send the good ones in a pull request. A theme is already one
TOML file of colour roles that every part of the desktop renders from, and
`simurvan theme check` already holds it to WCAG AA; only the ten built-in
files could be chosen.

## Decision

1. **One file each, in one folder.** A person's own theme is
   `~/.config/simurvan/themes/<name>.toml` (`$XDG_CONFIG_HOME` first). Its
   name is a lowercase letter, then lowercase letters, digits or dashes (at
   most 32), never a built-in theme's name or an earlier one; the `name` in
   the file is the file's name, or it is not read.
2. **Found like the built-in ones.** `simurvan_theme::find` looks in the
   built-in themes, then the folder; every command that takes a theme
   (`render`, `apply`, `appearance set --theme`, `system.toml`'s
   `appearance.theme`) takes one's own.
3. **Its picture** is a `.jpg` named in `wallpaper`: beside the theme's file
   when it is there, else among the pictures Simurvan installs.
4. **`simurvan theme new <name> [--from <theme>] [--title <words>]`** writes
   a copy of another theme's file, named for the new one, with a line of
   words for the room; once, never over a file that is there.
5. **`simurvan theme check [<name>|<file>]`** checks every theme, one's own
   included, or the one named; a file's path checks a theme before it is
   put anywhere (the file a pull request adds to `themes/`).
6. **In the Themes room**, after the built-in ones, marked "Yours" (`own` in
   `theme list --json`). A theme that does not read or fails its checks is
   said on stderr and left out, so the room never offers one that cannot be
   kept. The room says how to start one.
7. **Sending one in** is two files and two lines: `themes/<name>.toml`,
   `wallpapers/<name>.jpg`, and the name in `BUILTIN` and in the room's
   order. A test fails when a file in `themes/` is not built in.
   `docs/THEMES.md` is the guide: what each colour role is for, the
   contrast it needs, and the pull request.

## Consequences

- Themes can be made without building anything; the desktop tries them in
  the room before they are kept.
- A broken own theme never stops a command that lists themes; a command
  that names it says what is wrong.
- The folder is read when the room opens and when a theme is asked for by
  name; nothing watches it.
