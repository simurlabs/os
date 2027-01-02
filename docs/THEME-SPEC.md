# theme.toml, schema 1

This is the contract for a Simurvan theme (ADR 0381). The code follows
this page; when the two disagree, the code is wrong. A theme written to
schema 1 today reads the same on every Simurvan that reads schema 1.

A theme is a folder named for the theme, in `~/.config/simurvan/themes/`
(one's own; in the switcher as soon as it is there, ADR 0398) or among
the built-in ones. One file in it, `theme.toml`,
says everything about its colours, its shape and its background. Its
pictures and films sit beside it. Nothing in a theme runs: it is data.
[THEMES.md](THEMES.md) shows how to make one, try it and send it in.

## The smallest theme

```toml
name = "forest-night"

[seed]
base   = "#141A17"
text   = "#E6EEE8"
accent = "#7FD1A0"
```

That is a whole theme: every role, the terminal's sixteen colours, the
shape, and every app's file are made from it. Each key below is optional
unless it says otherwise, and each adds to what is there.

## The keys

| Key | Value | When left out |
|---|---|---|
| `schema` | `1` | 1 |
| `name` | required: a lowercase letter, then lowercase letters, digits and dashes, at most 32; in a folder, the folder's name is the theme's whatever this says (ADR 0398) | (required) |
| `display_name` | plain words, at most 32 characters | the name's words with capitals: `forest-night` is "Forest Night" |
| `description` | plain words, at most 60: what it looks like ("Moss, amber") | none |
| `author` | plain words, at most 48 | none |
| `version` | `MAJOR.MINOR.PATCH`, such as `1.0.0` | none |
| `variant` | `"dark"` (light words on a dark base) or `"light"` | light when `base` is lighter than `text`, else dark |
| `wallpaper` | a `.jpg`, `.png` or `.webp` name (ADR 0421): beside the file, else one Simurvan installs | the folder's first picture, else the base colour |
| `[seed]` | `base`, `text`, `accent`, all three; `second` and `danger` if you want them | no seeds: then `[colors]` names all 13 roles |
| `[colors]` | any of the 13 roles, `"#RRGGBB"` | grown from the seeds |
| `[terminal]` | `ansi`, all 16 colours | grown from the roles |
| `[shape]` | any of its six keys | Simurvan's own: square, a 1 px line |
| `[background]` | what is behind the windows | the folder's first picture, else the base colour |
| `[motion]` | how fast a moving background moves | 15 frames a second at half size |

Beside `theme.toml`, a theme's folder may hold its preview (ADR 0404):
`preview.png`, `preview.jpg`, `preview.jpeg` or `preview.webp`, the name
in any case, PNG first when there are several. It is the picture on the
theme's card in the Themes room; without one the card shows the theme's
own picture. `simurvan theme list --json` gives it as `preview`, a full
path or `null`, and each theme's card carries the colours of its palette
strip (`colors`: `base`, `surface`, `raised`, `border`, `text`, `muted`,
`accent`, `turquoise`, `success`, `warning`, `danger`).

Plain words are letters and digits of any script, spaces and
`- , . ( ) ! ?`. Any other key is an error, so a typo never quietly does
nothing. Every error names its key, such as
`background.params.speed: must be 0.25–2`.

### [seed]

| Seed | Grows |
|---|---|
| `base` | the back of everything: `base`, and `surface`, `raised` and `border` stepped from it |
| `text` | words: `text`, and the quieter `subtext` and `muted` |
| `accent` | what is chosen: `accent`, the fill behind it, and the strength of every other voice |
| `second` | the second voice, `turquoise` (a project's colour); a turquoise of the accent's strength when left out |
| `danger` | what cannot be undone, `danger`; a red of the accent's strength when left out |

`mode` (`"dark"` or `"light"`) may be written in `[seed]` instead of
`variant`; when both are written they must agree.

### The 13 roles

Colours are roles, not places: each role colours the same kind of thing
in every app.

| Role | What it colours |
|---|---|
| `base` | the desktop and the back of everything |
| `surface` | windows, the menu, panels, cards |
| `raised` | a row under the pointer, a field, a pressed button |
| `border` | hairlines and the frame of a window not in front (never words) |
| `text` | words |
| `subtext` | secondary words |
| `muted` | hints, times, line numbers, the quietest words |
| `accent` | what is chosen or in front: the active window's frame, a switch that is on, a link |
| `accent_soft` | the fill behind something chosen: a selection, a current row |
| `turquoise` | the second voice: a project's colour, types in code |
| `success` | what went well; strings in code |
| `warning` | what needs a look; numbers in code |
| `danger` | what cannot be undone; errors |

### [terminal]

```toml
[terminal]
ansi = [
    "#262938", "#E99A8E", "#93CDA2", "#E5C07E", "#9EB0DE", "#C9A8D6", "#7FC9C0", "#C1BCC4",
    "#9C98A6", "#F0AEA4", "#A9DAB5", "#EFD3A0", "#B6C4E8", "#D9C0E3", "#9DD8D0", "#E7E2E0",
]
```

Black, red, green, yellow, blue, magenta, cyan and white, then the same
eight bright. Written, all sixteen are kept as they are. Colours 1 to 6
and 8 to 14 are read as words and are held to the readability rule;
0, 7 and 15 are not.

### [shape]

| Key | What it shapes | Simurvan's own |
|---|---|---|
| `radius_window` | corners of the shell's panels, the bar and the launcher | 0 |
| `radius_control` | corners of controls inside them; never larger than `radius_window` | 0 |
| `border_width` | the shell's hairlines, in pixels | 1 |
| `shadow` | `"none"`, `"soft"` or `"deep"` | `"deep"` |
| `window_rounding` | corners of application windows | 0 |
| `window_border` | the border around application windows, in pixels | 2 |

### [background]

What is behind the windows. `kind` is one of:

- `still`: a picture, `path = "wallpapers/<n>-<name>.jpg"` (or `.png`,
  `.webp`, one still picture within its size; ADR 0421) in the
  folder; without `path`, the base colour.
- `shader`: one of Simurvan's own moving backgrounds, coloured by the
  theme: `shader = "lajvard-night"` (params `speed` 0.25–2, `density`
  0.5–2, `nebula` 0–1), `"chini-tiles"` (`speed`, `sheen` 0–1,
  `breathe` 0–1) or `"abrisham-silk"` (`speed`, `ribbons` 1–6, `glow`
  0–1), with `period` (10–600 seconds, one seamless loop), `still_at`
  (the moment whose frame is the still), `[background.params]` and
  `[background.intro]` (`style` none, fade, kindle, draw or unfurl;
  `seconds` 0–5). A theme never brings shader code of its own.
- `video`: films of the theme's own, `intro` (played once) and `loop`
  (played over and over), each a `.mp4`, `.webm` or `.mkv` file in the
  folder, and `path`, the still picture.

```toml
[background]
kind = "shader"
shader = "abrisham-silk"
period = 40.0
still_at = 16.0

[background.params]
speed = 0.6
ribbons = 3.0

[background.intro]
style = "unfurl"
seconds = 2.4
```

Without `[background]`, the folder's first picture is the theme's
(`wallpapers/1-<name>.jpg`), else the base colour. Films named
`intro.mp4` and `loop.mp4`, or `backgrounds/intros/<stem>.mp4` and
`backgrounds/loops/<stem>.mp4` for one picture, play without being
named (THEMES.md).

### [motion]

| Key | Range | When left out |
|---|---|---|
| `fps` | 1–30 | 15 |
| `scale` | 0.25–1, the size it is drawn at | 0.5 |
| `battery_fps` | 1–15 | 5 |
| `battery_scale` | 0.25–1 | ⅓ |
| `still_below_percent` | 0–100: the still below this much battery | 20 |

## What is grown

Everything grown is grown in OKLCH: hue and strength come from the seeds,
lightness is stepped from the base.

- `surface`, `raised` and `border` are the base a few steps toward the
  words (lighter on a dark theme, darker on a light one).
- `subtext` and `muted` are the text, a fifth and two fifths of the way
  toward the base.
- `accent_soft` is a faint accent, a step from the base.
- `turquoise`, `success`, `warning` and `danger` take the accent's
  lightness and strength, in their own hues (or `second` and `danger`).
- The terminal's red, green, yellow and cyan are danger, success, warning
  and turquoise; blue and magenta take the accent's strength; the bright
  ones are a step toward the words.

Then each grown colour that is read as words moves, in lightness only,
until it meets the readability rule. A value you wrote is never moved,
and neither is the base.

## Readability

One rule, for every theme and every format:

- Every pair of words on a ground reads at **4.5:1** (WCAG AA): each word
  role and terminal colour 1–6 and 8–14 on `base`, `surface` and `raised`,
  `text` on `accent_soft`, and every pair Neovim and the other apps draw
  (a search match, a diff line, a selected row, a button's label).
- Body text at **7:1** on `base`, `surface` and `raised` earns the **high
  readability** badge. It is said, never required.

`simurvan theme check <name>` names every pair below 4.5:1, the app it is
drawn in, its ratio, and the nearest change in lightness only that makes
it read; `simurvan theme check --fix <name>` writes those changes into
your `theme.toml`.

A theme of your own that does not read is still worn (ADR 0399). Grown
colours are moved as above; a colour you wrote that does not read is worn
lifted, in lightness only, until it does (your file is left as it is;
`--fix` writes the lifted colour into it), and the desktop shows a notice
naming the worst pair ("Forest Night: muted on raised is 3.9:1 in the
shell, needs 4.5:1"). What `theme check` finds is a notice: it fails only
for a theme that cannot be read, or with `--strict`. `strict = true` under
`[theme]` in system.toml wears the built-in theme of its name instead.
The built-in themes always pass.

## Stability

- Within schema 1, roles and keys are only ever added, never renamed,
  removed or given another meaning.
- A role added later is grown from the roles there now, so a theme
  written today is never missing it.
- A value written is kept exactly, in every Simurvan that reads schema 1.
- A change that cannot keep these promises is schema 2, with `simurvan
  theme migrate` to move a theme to it and two releases in which both
  read.

## Files from before

`colors.toml` (ADR 0283) and `theme.json` (ADR 0354) still read exactly
as they did, and are deprecated: `simurvan theme migrate <name>` writes
the same theme as `theme.toml` beside them, and writes it only once every
app's file is proven the same, byte for byte. A folder that holds
`theme.toml` is read from it; the older file is then left unread, and can
be removed. In a `theme.json`, `seed`, `colors`, `background` and
`motion` are the same as `[seed]`, `[colors]`, `[background]` and
`[motion]` here.
