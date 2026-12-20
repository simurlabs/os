# Themes: make your own, and share it

A Simurvan theme is one small TOML file of colours. The shell, the windows'
frames, the lock screen, the terminal, the editor and the other apps all
draw from it, so one file changes the whole desktop. (ADR 0252.)

## Make one

```sh
simurvan theme new forest-night --from night
```

This writes `~/.config/simurvan/themes/forest-night.toml`: a copy of Night,
named for your theme. Open it and change the colours. Your theme is in the
Themes room at once: press `SUPER+SHIFT+T`, move to it with the arrows and
the whole desktop tries it on; Enter keeps it, Esc puts yours back. Your
own themes come after the built-in ones and say "Yours".

Check it whenever you change it:

```sh
simurvan theme check forest-night
```

`ok` means it can be kept. Anything else names the colour pair that is too
hard to read and by how much. The Themes room leaves out a theme that does
not pass, so a theme you can pick always reads well.

A name is lowercase letters, digits and dashes, starting with a letter (at
most 32), and not the name of a built-in theme. The file's name and the
`name` inside it are the same.

## What each colour is for

Colours are roles, not places. Every role used for text must reach 4.5:1
against `base`, `surface` and `raised` (WCAG AA); the check holds you to it.

| Role | What it colours |
|---|---|
| `base` | the desktop, the back of everything |
| `surface` | windows, the menu, panels, cards |
| `raised` | a row under the pointer, a field, a pressed button |
| `border` | hairlines (never text) |
| `text` | words |
| `subtext` | secondary words |
| `muted` | hints, times, the quietest words |
| `accent` | what is chosen or in front: the active window's frame, a switch that is on |
| `accent_soft` | the fill behind something chosen |
| `turquoise` | the second voice: a project's colour |
| `success`, `warning`, `danger` | what went well, what needs a look, what cannot be undone |

`variant` is `dark` or `light` and must match the colours. `description` is
a few words shown under the name in the Themes room ("Ember dusk, coral").
`[terminal] ansi` are the terminal's 16 colours; colours 1 to 6 and 8 to 14
must also read on every background. `[shape]` stays as it is: Simurvan's
windows are square.

### A picture

`wallpaper = "forest-night.jpg"` shows that picture on the desktop and
under the lock screen when no other picture is chosen. Put the `.jpg`
beside your theme's file; a name that is not there is looked for among the
pictures Simurvan installs, so `wallpaper = "valley.jpg"` works too. Leave
the line out for the base colour.

## Share it

A theme you like can become one everyone gets, through a pull request:

1. Copy your file to `themes/<name>.toml`, and its picture, if any, to
   `wallpapers/<name>.jpg` (a landscape picture under 1 MiB, that you
   made or may share under the project's licence).
2. Add the theme to `BUILTIN` in `crates/simurvan-theme/src/lib.rs` and to
   `THEMES` in `crates/simurvan-cli/src/appearance_panel.rs` (the room's
   order), one line each.
3. Remove `# your own theme` from the top comment and say in one line what
   it looks like. Its name is an English word anyone can say.
4. Run `simurvan theme check themes/<name>.toml` and `cargo test -p
   simurvan-theme`, then open the pull request. CI checks every theme's
   contrast and that every file in `themes/` is listed.

Title it `feat(theme): <Name>` and attach a screenshot of the Themes room
with it tried on.
