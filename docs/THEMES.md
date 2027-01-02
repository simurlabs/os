# Themes: make your own, and share it

Drop a folder in `~/.config/simurvan/themes/` and it's in the switcher.
Nothing to install, no command to run: copy it in with your file manager
or `cp -r`, press `SUPER+SHIFT+T`, and it is there. Rename the folder and
the theme is renamed; delete it and it is gone. (ADR 0398.)

A Simurvan theme is a folder. One small file of colours in it,
`theme.toml`, colours the shell, the windows' frames, the lock screen,
the terminal, the editor and the other apps. Its pictures sit beside it.
Nothing in a theme runs: it is data. (ADR 0252, ADR 0283, ADR 0381.)
The built-in themes are folders laid out the same way, one each in
`/usr/share/simurvan/themes/<name>/`, read by the same loader: copy one
into your own folder and it is yours to change. (ADR 0400.) The themes a
package installs there beside them (simurvan-themes: Everforest, Nord and
the rest) are in the switcher too, after the built-in ones, the moment
they are installed; your own theme of one's name is worn over it, as over
a built-in. (ADR 0418.)

Every key `theme.toml` takes, and the promise that a theme written today
keeps reading the same, are in [THEME-SPEC.md](THEME-SPEC.md). A name and
three colours are a whole theme:

```toml
name = "forest-night"

[seed]
base   = "#141A17"
text   = "#E6EEE8"
accent = "#7FD1A0"
```

`colors.toml` and `theme.json` from before still read as they did;
`simurvan theme migrate <name>` writes either as `theme.toml`, proven to
colour every app the same. `[seed]`, `[colors]`, `[shape]` and
`[terminal]` are the same in all three.

## A theme in five minutes

Start one:

```sh
simurvan theme new forest
```

This makes `~/.config/simurvan/themes/forest/theme.toml`, a copy of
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

Save it. Press `SUPER+SHIFT+T`, move to Forest with the arrows (or type
`for`), and the whole desktop tries it on; Enter keeps it, Esc puts yours
back. Your own themes come after the built-in ones.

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

`ok` means it reads everywhere (`ok, high readability` when your text
reads at 7:1). Anything else names each colour pair that is too hard to
read, the app it is drawn in, by how much, and the nearest colour, in
lightness only, that reads (`fix: colors.muted #4A524D -> #87908B`).
`simurvan theme check --fix forest` writes those colours into your
`theme.toml`, keeping your comments. What it finds is a notice, never a
refusal: a theme of yours that does not pass is still worn, its faint
words lifted until they read, with a notice naming its worst pair
(`--strict` makes the check fail on a notice, `--verbose` adds hints);
`strict = true` under `[theme]` in system.toml wears the built-in theme
of its name instead (ADR 0381). `simurvan theme check ~/.config/simurvan/themes/forest` checks
a folder wherever it is.

## The folder

```
forest/
  theme.toml           required (or colors.toml / theme.json from before)
  wallpapers/          optional
    1-forest.jpg       the theme's own picture: the first one
    2-mist.jpg         more, in the order of their numbers
  preview.png          optional: the theme's card in the Themes room
  override/            optional: whole files for a few apps (see below)
```

- **The name.** The folder's name is the theme's: a lowercase letter,
  then lowercase letters, digits and dashes, at most 32. A folder named
  otherwise (`Forest Night/`) is passed over, and `simurvan theme list`
  says to rename it. `name` in the file need not match; the folder wins,
  so a renamed folder is the renamed theme at once. A built-in theme's
  name makes yours worn over the built-in.
- **The preview** is the picture on the theme's card in the Themes room:
  `preview.png`, `preview.jpg`, `preview.jpeg` or `preview.webp`, in any
  case (`Preview.JPG` too); PNG first when there are several. Without
  one, the card shows the theme's own picture. A landscape picture at
  16:10 or 16:9 shows whole; it is cut to the card otherwise (ADR 0404).
- **Anything else** in the folder (notes, a GIF preview, scripts, the
  sources of your pictures) is simply not used. A picture in
  `wallpapers/` named otherwise than below is not used either, and
  `simurvan theme check` says how to name it.
- **Pictures** are `.jpg`, `.png` or `.webp` files named
  `<number>-<name>.jpg` (or `.png`, `.webp`; lowercase letters, digits and
  dashes after the number). A PNG or WebP must be one still picture (not
  an animated PNG or WebP; a moving background is a film) of at most
  16384 pixels a side and 64 megapixels in all; one that is not is passed
  over, and `simurvan theme check` says why (ADR 0421). The lowest number is the
  theme's own picture, on the desktop and under the lock screen when you
  chose none on the Appearance page. With no `wallpapers/`, the desktop is
  the base colour; `wallpaper = "valley.jpg"` in your theme's file wears
  one of the built-in themes' pictures instead, found in its theme's
  folder.
- **Words.** `display_name` (at most 32 characters: the name under the
  theme's card, and what typing in the Themes room finds) and
  `description` (a few words, at most 60) are plain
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

## Pictures that stay sharp

A picture goes soft, blocky or banded in four ways: made larger by plain
resizing, saved at low quality or with its colour at half resolution,
cut to 8 bits with nothing over a smooth sky's steps, or screenshotted at
a fractional scale. `tools/pictures.py` closes each (ADR 0422):

```sh
# a wallpaper from your source, 3840x2160 (or --size 5120x2880, 6144x3456)
tools/pictures.py make ~/art/dusk.png themes/forest/wallpapers/2-dusk.jpg

# is it at the bar?
tools/pictures.py check --new themes/forest/wallpapers/2-dusk.jpg

# a screenshot of the screen you are on, at its own pixels
tools/pictures.py shot ~/Pictures/forest.png
```

- **Larger only through an upscaler.** A source smaller than the screen
  is enlarged with Real-ESRGAN (`realesrgan-ncnn-vulkan`, at 4x; `--model
  realesrgan-x4plus-anime` for flat illustration), or refused; it is
  never stretched. `--detail 60` keeps 60 % of the upscaler's texture
  when it looks painted.
- **Scaled in linear light** with Lanczos at 16 bits, cropped to 16:9
  from the centre (`--gravity north` keeps the top).
- **A fine grain before 8 bits** (`--grain 0.6` levels by default, `0`
  for none) so a dark sky has no bands; invisible at a normal distance.
- **Saved at quality 94, 4:4:4**, progressive, with no metadata. The bar
  for a picture you send in is quality 92 or more, 4:4:4, at most 4 MiB.
- **A source in Display P3 or Adobe RGB** is refused: convert it to sRGB
  in your editor first, where you can see the result.
- **Screenshots**: `shot` refuses a screen at 1.25 or 1.5; set it to 1, 2
  or 3 for the shot. The pointer is left out.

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

1. Copy your folder, as it is, to `themes/<name>/`: its
   `themes/<name>/theme.toml`, its `wallpapers/`, its films and
   `preview.png` if it has them. A built-in theme is the same folder as
   yours, and the package installs it whole. A picture is a
   3840x2160 landscape `.jpg` at the bar in *Pictures that stay sharp*
   (quality 92 or more, 4:4:4, at most 4 MiB; `tools/pictures.py make`
   writes it so) that you made or may share under the project's licence,
   and its name after the number is no other theme's.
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

## Community themes (ADR 0420)

Simurvan can wear the themes of the public theme registry of another
desktop's community, whose theme authors make each theme in their own
repository. They are credited, never copied: each is fetched from its
author's repository to your machine only, at the commit the registry
checked, and its author, repository and licence stay with it ("No
licence stated" when the repository states none).

An imported theme brings its **colours, pictures and films**, and nothing
else: your bar, windows, lock screen, menu, fonts, icons, corners and
motion stay Simurvan's own, recoloured. Its palette becomes a plain
`theme.toml` in one's own themes, read, checked and worn like any other:

| Simurvan | From the theme's palette |
|---|---|
| seeds base, text, accent | `background`, `foreground`, `accent` (else `blue`, `color4`) |
| seeds second, danger | `cyan`, `red` |
| `accent_soft` | `selection` |
| `turquoise`, `success`, `warning`, `danger` | `cyan`, `green`, `yellow`, `red` |
| surface, raised, border, subtext, muted | grown from the seeds |
| the terminal's 16 colours | as the theme's own terminal draws them, when it gives all 16 |

Every one is readable: a colour that does not read is worn lifted in
lightness, and one that cannot be lifted is grown instead
([theme-import-contrast.md](theme-import-contrast.md)). Its JPEG, PNG
and WebP stills and their films are kept byte for byte (ADR 0421); GIF
and SVG stills, moving PNG and WebP pictures,
code, shaders, other apps' files, icons, cursors, fonts and sounds are
left out, each said in the theme's report (`.import/report.txt` in its
folder).

- `simurvan theme catalog --query forest --mode dark` lists them (JSON:
  each with its author, licence, repository, readability badge and
  download size); the catalog is fetched only when you ask, at most once
  an hour, and kept for when you are offline.
- `simurvan theme install <name>` (`--dry-run` to see first) installs one
  into your own themes, converted; it is in the Themes room at once, last,
  under "Community themes". A folder of your own of that name is never
  replaced; a shipped theme's name gets `-imported` after it.
- `simurvan theme update` moves each to the commit the catalog lists now;
  one you changed, or one no longer listed, is kept as it is. Once
  installed, a theme needs nothing from the catalog again.

The "More themes" catalog in the menu comes with the next change.

## theme.json (ADR 0354)

A theme folder may hold `theme.json` beside, or instead of, `colors.toml`
(which keeps working; a folder with both reads `theme.json`):

```json
{
  "schema": 1,
  "name": "forest",
  "display_name": "Forest",
  "version": "1.0.0",
  "author": "You",
  "variant": "dark",
  "seed": { "accent": "#D9B66C", "base": "#16244F", "text": "#EEF1F8" },
  "colors": { "danger": "#EC9A79" },
  "background": { "kind": "still", "path": "wallpapers/1-forest.jpg" },
  "motion": { "fps": 15, "scale": 0.5 }
}
```

- `schema` is 1; `version` is `MAJOR.MINOR.PATCH`; `display_name` and
  `author` are plain words.
- `seed` grows every role (as `[seed]` does); `colors` writes any of the
  thirteen roles by hand, kept exactly. Text grown from its seed is lifted
  toward 7:1; every word must read at 4.5:1, as in every theme, and text
  at 7:1 earns the high-readability badge (ADR 0381).
- `background.kind` is `still` (an optional `path`,
  `wallpapers/<n>-<name>.jpg`, `.png` or `.webp` in the folder; without
  it, the base colour)
  or `shader`: one of Simurvan's own, `lajvard-night` (params `speed`
  0.25–2, `density` 0.5–2, `nebula` 0–1), `chini-tiles` (`speed`,
  `sheen` 0–1, `breathe` 0–1) or `abrisham-silk` (`speed`, `ribbons`
  1–6, `glow` 0–1), with `intro {style: none|fade|kindle|draw|unfurl,
  seconds 0–5}`, `period` (10–600 seconds, one seamless loop) and
  `still_at` (the moment whose frame is the still). A theme never brings
  shader code of its own.
- `motion`: `fps` 1–30 (15), `scale` 0.25–1 (0.5), `battery_fps` 1–15
  (5), `battery_scale` 0.25–1 (⅓), `still_below_percent` 0–100 (20).
  `fps` is the loop's; the intro plays at 15 at least (ADR 0363).

Every mistake is named by its field, such as
`background.params.speed: must be 0.25–2`.

### A moving background: a shader's settings, or a film of your own (ADR 0355)

Night, Porcelain and Lapis move: their `theme.json` names
`abrisham-silk`, `chini-tiles` and `lajvard-night`. To change how one
moves, copy its `theme.json` into a theme of your own with the same
name, which is worn over the built-in (`mkdir -p
~/.config/simurvan/themes/night && cp
/usr/share/simurvan/themes/night/theme.json ~/.config/simurvan/themes/night/`),
then set its shader's params, `intro.seconds` (or `"style": "none"` for
no intro) or `motion`, for example a calmer Night:

```json
"background": { "kind": "shader", "shader": "abrisham-silk",
  "params": { "speed": 0.6, "ribbons": 3, "glow": 0.3 },
  "intro": { "style": "unfurl", "seconds": 2.4 }, "period": 40, "still_at": 16 },
"motion": { "fps": 12, "scale": 0.5 }
```

A film needs no settings at all. Put it in your theme's folder and apply
the theme (`simurvan theme set <name>`):

- `intro.mp4` plays once when you log in or switch to the theme, then
  `loop.mp4` plays over and over (`.webm` and `.mkv` work too; either one
  alone works). Make the loop's last frame meet its first.
- For one picture only: `backgrounds/intros/<stem>.mp4` and
  `backgrounds/loops/<stem>.mp4`, where `<stem>` is the picture's name
  without its number: `wallpapers/1-forest.jpg` is `forest`. The film of
  the picture shown wins over the theme's own.
- Or name them: `"background": { "kind": "video", "intro":
  "films/dawn.mp4", "loop": "films/sea.webm", "path":
  "wallpapers/1-sea.jpg" }`. Named files must be in the folder, at most two
  folders down (`films/sea/loop.mp4`, not `films/sea/day/loop.mp4`), so
  the Themes room sees them change; `path` is the still.

Films are muted, play with hardware decoding where there is one, pause
behind a fullscreen or tiled window, and show the still picture on
battery, with the power saver, with Reduce motion or `"motion": "still"`
in `~/.config/simurvan/wallpaper.json`, and whenever a film cannot play.
Keep them short and small: they live in your folder, not in Simurvan.

#### Gapless, proven (ADR 0357)

`simurvan theme check <name>` proves a theme's films gapless when ffmpeg
is installed (it comes with the desktop's video support):

- every film is silent (no audio stream; make it with `ffmpeg ... -an`)
  and its timestamps start at 0;
- the intro's last frame is the loop's first, and the loop's last frame
  is its first: the same frame, or no bigger a change than the film's own
  last step, so motion that carries on through the handoff passes and a
  jump or a black frame fails;
- the poster, the picture shown when the film is still (battery, Reduce
  motion, the lock screen), is the loop's first frame: export that frame
  as `wallpapers/1-<stem>.jpg`
  (`ffmpeg -i loop.mp4 -frames:v 1 -q:v 2 wallpapers/1-sea.jpg`). Only
  the still a film belongs to is its poster: the theme's own film's is
  the theme's picture (`[background]`'s `path`, else the first
  wallpaper), a picture's own film's is that picture; your other
  wallpapers are pictures in their own right (ADR 0399).

Without ffmpeg it says `films: skipped: ffmpeg not installed`, never ok.

### The lock screen (ADR 0357)

The lock screen shows your theme's still frame, blurred and dimmed:
the frame of its moving background (Night, Porcelain and Lapis), else its
picture (a film's poster), else its colour. It is one file,
`~/.local/state/simurvan/still.png`, made when the theme is applied and
again once each lock screen is up, when what it comes from changed, for
the next lock (ADR 0379: the lock screen never waits for it, so a closed
lid or Sleep is locked at once); `simurvan theme still` makes it by hand
and prints its path. While the
screen is locked the moving background stops.

### The login screen (ADR 0358)

The login screen wears your theme's `accent`: the Simurgh, its halo and the
password line, on the same night background (your picture is never shown
there). An accent under 3:1 on the night `#1A1D24` keeps saffron, so a dark
accent is fine for the desktop and still leaves a visible bird. The colour
reaches the login screen at the next `simurvan theme apply` (any theme
change, and every login); with several people, the last one wins.

### Your theme over a built-in one

A folder of yours with a built-in's name (`~/.config/simurvan/themes/night/`)
is worn in its place; `simurvan theme list` shows it as "yours, over
Night". If it does not read, the built-in Night is worn, and the reason is
said and kept in `~/.local/state/simurvan/theme-error.json`; if it reads
but fails the check, yours is worn with a notice (ADR 0381). `simurvan theme check night`
checks yours as it is.

### Grow, install, remove

- `simurvan theme new forest --from-seed '#B5446E'` (or `--from-image
  picture.jpg`, `--variant light`) writes a checked `theme.json`.
- You need no install: a folder in `~/.config/simurvan/themes/` is a
  theme. `simurvan theme install <folder>` or `simurvan theme install
  https://example.org/you/forest.git` is a plain copy into that folder,
  for a theme you fetch: it copies the files a theme is made of
  (`theme.toml`, `theme.json`, `colors.toml`, its preview, `README.md`,
  `LICENSE`, `wallpapers/<n>-<name>.jpg|png|webp` (a PNG or WebP only
  when it is a still within its size), `override/` data files and its
  films: `intro.*`, `loop.*`, `backgrounds/intros|loops/<stem>.*`, any the
  manifest names, `.mp4`, `.webm` or `.mkv`, really that kind of file, at
  most 128 MiB each) and leaves out everything else, saying what: a
  link, a script, notes. It never refuses a theme for what else its folder
  holds. The theme takes its folder's name (a repository's own name for
  a git URL), as a folder copied in does. Copies are written without an
  executable bit, and nothing in a theme is ever run. `simurvan theme new <name> --from <theme>`
  carries its films the same way.
- `simurvan theme set forest` wears it now; `simurvan theme remove forest`
  removes it (built-in themes stay).

Plugins will live in `~/.config/simurvan/plugins/<id>/` (ADR 0355); that
folder is reserved and nothing reads it yet.

