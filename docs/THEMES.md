# Themes: make your own, and share it

A Simurvan theme is a folder. One small file of colours in it,
`colors.toml`, colours the shell, the windows' frames, the lock screen,
the terminal, the editor and the other apps. Its pictures sit beside it.
Nothing in a theme runs: it is data. (ADR 0252, ADR 0283.)

## A theme in five minutes

Start one:

```sh
simurvan theme new forest
```

This makes `~/.config/simurvan/themes/forest/colors.toml`, a copy of
Sunset named for your theme (`--from night` starts from another). Open it,
delete everything from `[colors]` down, and write three colours instead:

```toml
name = "forest"
display_name = "Forest"
description = "Moss, amber"

[seed]
base   = "#16201A"   # the back of everything
text   = "#E4EADF"   # words
accent = "#D8A657"   # what is chosen
mode   = "dark"      # light words on a dark base; "light" for the other way
```

Save it. Press `SUPER+SHIFT+T`, move to Forest with the arrows, and the
whole desktop tries it on; Enter keeps it, Esc puts yours back. Your own
themes come after the built-in ones and say "Yours".

That is a whole theme. Simurvan grows the other ten roles and the
terminal's sixteen colours from your three seeds:

- `surface`, `raised` and `border` are your base, a few steps lighter (a
  few steps darker on a light theme).
- `subtext` and `muted` are your text, quieter.
- `accent_soft`, the fill behind something chosen, is a faint accent.
- `turquoise` (a project's colour), `success`, `warning` and `danger`
  take your accent's strength, in their own hues.
- The terminal's red, green, yellow and cyan are danger, success, warning
  and turquoise; blue and magenta take your accent's strength; the bright
  ones are a step brighter.

Each grown colour keeps its hue and strength, and only its lightness moves,
as far as it must to be easy to read (see Contrast below). Your accent and
your text are seeds too: when one of them is too faint to read on your
base, it is made lighter or darker until it reads, never another colour.

Two more seeds, when you want them:

```toml
second = "#7FC9C0"   # the second voice (turquoise): a project's colour
danger = "#E99A8E"   # what cannot be undone
```

### Pin any colour

Any role you write in `[colors]` is kept exactly as you wrote it; the
seeds grow only the ones you leave out:

```toml
[colors]
muted   = "#9A9588"
surface = "#1C2620"
```

The same holds for `[terminal] ansi`: written, all sixteen are yours.
A theme with no `[seed]` names every role in `[colors]`, `variant` and
`[terminal]`, as the built-in themes do.

## Check it

```sh
simurvan theme check forest
```

`ok` means it can be kept. Anything else names the colour pair that is too
hard to read and by how much, or the line that is not right. The Themes
room leaves out a theme that does not pass, so a theme you can pick always
reads well. `simurvan theme check ~/.config/simurvan/themes/forest` checks
a folder wherever it is.

## The folder

```
forest/
  colors.toml          required
  wallpapers/          optional
    1-forest.jpg       the theme's own picture: the first one
    2-mist.jpg         more, in the order of their numbers
  preview.png          optional: how the theme looks
  override/            optional: whole files for a few apps (see below)
```

- **The name.** The folder's name is the theme's, and `name` in
  `colors.toml` is the same: a lowercase letter, then lowercase letters,
  digits and dashes, at most 32, and not the name of a built-in theme.
- **Pictures** are `.jpg` files named `<number>-<name>.jpg` (lowercase
  letters, digits and dashes after the number). The lowest number is the
  theme's own picture, on the desktop and under the lock screen when you
  chose none on the Appearance page. With no `wallpapers/`, the desktop is
  the base colour; `wallpaper = "valley.jpg"` in `colors.toml` wears one of
  the pictures Simurvan installs instead.
- **Words.** `display_name` (at most 32 characters) and `description` (a
  few words under the name in the Themes room, at most 60) are plain
  words: letters and digits of any script, spaces and `- , . ( ) ! ?`.
- **Older themes.** A single file, `~/.config/simurvan/themes/<name>.toml`,
  still works. A folder of the same name comes first.

### Override, for data only

A theme can give the whole file for a few apps whose files are colours and
nothing else. Put it in `override/` under its name there:

| File in `override/` | App |
|---|---|
| `btop.theme` | btop |
| `bat.tmTheme` | bat |
| `gtk4.css` | GTK 4 and libadwaita apps |
| `gtk3.css` | GTK 3 apps |
| `zed.json` | Zed |
| `qt.conf` | Qt apps (qt6ct palette) |

It is used as it is, instead of the file Simurvan makes from your colours,
and `simurvan theme check` does not read the colours inside it. Any other
file is refused, and the theme with it, saying why: Hyprland's and
Neovim's files are Lua, the lock screen's, foot's, fuzzel's, mako's, fzf's,
LazyGit's, lazydocker's, mpv's and imv's can run commands, qutebrowser's is
Python, and the shell's colours are only ever made by Simurvan. A theme
never carries anything that runs.

## Contrast

Colours are roles, not places. Every role used for words must reach 4.5:1
against `base`, `surface` and `raised` (WCAG AA). So must the terminal's
colours 1 to 6 and 8 to 14, `text` on `accent_soft`, and every pair the
editor and the other apps draw (a search match, a diff line, a selected
row). The check holds a theme to all of them; seeds are grown to meet them.

| Role | What it colours |
|---|---|
| `base` | the desktop, the back of everything |
| `surface` | windows, the menu, panels, cards |
| `raised` | a row under the pointer, a field, a pressed button |
| `border` | hairlines (never words) |
| `text` | words |
| `subtext` | secondary words |
| `muted` | hints, times, the quietest words |
| `accent` | what is chosen or in front: the active window's frame, a switch that is on |
| `accent_soft` | the fill behind something chosen |
| `turquoise` | the second voice: a project's colour |
| `success`, `warning`, `danger` | what went well, what needs a look, what cannot be undone |

`variant` (or `mode` in `[seed]`) is `dark` or `light` and must match the
colours. `[shape]` can be left out: Simurvan's windows are square.

## Send one in

A theme you like can become one everyone gets, through a pull request:

1. Copy your folder to `themes/<name>/colors.toml` (and its
   `wallpapers/`, and `preview.png` if it has one). A picture is a
   3840x2160 landscape `.jpg` under 1 MiB that you made or may share
   under the project's licence, and its name after the number is no other
   theme's.
2. A built-in theme names every colour, so what it looks like never
   changes when Simurvan's seeds do: run `simurvan theme render
   quickshell --theme <name>` and copy the colours into `[colors]`, and
   `simurvan theme render foot --theme <name>` for `[terminal]`, or keep
   the ones you pinned. Leave `[seed]` in; it records where they came from.
3. Add the theme to `BUILTIN` and `BUILTIN_PICTURES` in
   `crates/simurvan-theme/src/lib.rs`, and to `THEMES` in
   `crates/simurvan-cli/src/appearance_panel.rs` (the room's order), one
   line each.
4. Its name is an English word anyone can say, and its first comment says
   in one line what it looks like.
5. Run `simurvan theme check themes/<name>` and `cargo test -p
   simurvan-theme`, then open the pull request. CI checks every theme's
   contrast, that every folder in `themes/` is listed with its pictures,
   and that nothing in it runs.

Title it `feat(theme): <Name>` and attach a screenshot of the Themes room
with it tried on.
