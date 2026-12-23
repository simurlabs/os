# ADR 0283: A theme is a folder, grown from a few seeds

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0231 (every theme an English name, its own picture), ADR 0251 (the Themes room), ADR 0252 (your own themes)
- Amends: ADR 0252 decisions 1, 3, 4 and 7 (a theme was one file; its picture lay beside it or in `wallpapers/`; sending one in was two files); ADR 0231 decision 3 (the pictures' place in the repository)
- Changes: `themes/` (each theme a folder), `wallpapers/` (gone; the pictures are in their themes' folders); `crates/simurvan-theme` (new `seed.rs` and `safe.rs`; `lib.rs`, `render.rs`); `crates/simurvan-cli/src/main.rs` (`theme new`, `theme check`, `theme list --json`); `crates/simurvan-config/src/validate.rs`; `packaging/stage.sh`; `tests/package_test.sh`, `tests/shell_themes_test.sh`, `tests/e2e/check_handoff.py`; `docs/THEMES.md`

## Context

Saman approved a new pattern for Simurvan's themes. Three things made a
theme harder to make and to send in than it needs to be:

1. A theme was one TOML file of thirteen colour roles and sixteen terminal
   colours. Making one meant choosing twenty-nine colours that each pass
   the contrast check, by hand.
2. A theme's picture lived apart from it: in `wallpapers/` for a built-in
   theme, beside the file for one's own. A theme with more than one
   picture, or a preview, had nowhere to keep them.
3. Strings in a theme were checked in some places and not others. The
   2026-12-20 review found that an own theme's `wallpaper` went unescaped
   into the lock screen's hyprlang file, because `simurvan theme apply`
   does not run `check()`. The renderers escape what they know about, but
   a new renderer or a new field reopens the same hole.

## Decision

1. **A theme is a folder.** `themes/<name>/` in the repository and
   `~/.config/simurvan/themes/<name>/` for one's own hold:
   - `colors.toml`, required: the theme's name, words, colours and shape;
   - `wallpapers/`, optional: pictures named `<n>-<stem>.jpg`, in the
     order of `n`; the first is the theme's own picture;
   - `preview.png`, optional: how the theme looks (`preview` in
     `theme list --json`);
   - `override/`, optional: whole files for data-only apps (decision 4).

   The folder's name is the theme's, and `name` in `colors.toml` must be
   the same. One's own single file, `<name>.toml`, from ADR 0252, is still
   read; a folder of the same name comes first. `simurvan theme new`
   writes a folder. A built-in theme's picture comes along by name
   (`wallpaper = "sunset.jpg"`, one of the installed pictures); an own
   theme's pictures are copied.

2. **The built-in ten move into folders, and nothing they render
   changes.** Each `themes/<name>.toml` is now `themes/<name>/colors.toml`,
   and each `wallpapers/<name>.jpg` is `themes/<name>/wallpapers/1-<name>.jpg`.
   `BUILTIN_PICTURES` in `simurvan-theme` lists each built-in theme's
   pictures (they are embedded with the binary, as the colours are); a test
   holds it to the folders. The package installs each `colors.toml` (and a
   `preview.png`) in `/usr/share/simurvan/themes/<name>/`, and each picture
   as `/usr/share/simurvan/wallpapers/<stem>.jpg`, where it has always been.
   So the path `theme.json` gives the shell and the lock screen is the same
   path as before, and a theme of one's own that wears `valley.jpg` still
   finds it.

3. **A theme can be grown from a few seeds.** A `[seed]` table names
   `base`, `text` and `accent`, and `mode` (`dark` or `light`); `second`
   (the turquoise role) and `danger` are optional. Every role the theme
   leaves out of `[colors]`, and the terminal's sixteen colours when it has
   no `[terminal]`, are grown in OKLCH:
   - `surface`, `raised` and `border` are the base stepped in lightness
     toward the text (0.025, 0.06, 0.14), at the base's hue and chroma;
   - `subtext` and `muted` are the text moved toward the base (22% and 40%);
   - `accent_soft` is a faint accent (at most 0.06 chroma) a little off the
     base;
   - `turquoise`, `success`, `warning` and `danger` take the accent's
     lightness and its chroma (held to 0.07 to 0.14) at their own hues,
     unless `second` or `danger` names them;
   - the terminal's red, green, yellow and cyan are danger, success,
     warning and turquoise; blue and magenta take the accent's strength;
     the bright six are a step lighter (a step darker on a light theme).

   Then each grown colour has its lightness moved, and only its lightness,
   until every pair `simurvan theme check` holds the theme to reads at
   4.5:1: the text roles and the terminal on `base`, `surface` and
   `raised`, `text` on `accent_soft`, and every pair of the editor (ADR
   0235) and the other apps (ADR 0237). Where a pair still fails, the grown
   colour in it moves a step away from the other, first the roles (the
   terminal grown again from them), then the terminal's own, until none
   fails or nothing more can move. `base` never moves. The seeds `text`,
   `accent`, `second` and `danger` give their roles a hue, a chroma and a
   first lightness: a faint accent picked from a picture is made lighter or
   darker until it reads, never another colour.

4. **What is written wins.** Any role in `[colors]` and the whole
   `[terminal] ansi` are kept exactly as written; seeds grow only what is
   left out. A theme without `[seed]` must name every role, `variant` and
   `[terminal]`, as before, and says which roles are missing. A `variant`
   that differs from `[seed] mode` is refused. `[shape]` may be left out:
   square, a 1 px hairline, as every built-in dark theme has it.

5. **The built-in themes keep their full values.** Each built-in
   `colors.toml` still names all thirteen roles and all sixteen terminal
   colours (a test holds them to it), so a later change to how seeds grow
   never changes them. `crates/simurvan-theme/tests/golden.tsv` holds the
   SHA-256 of all 19 targets for all 10 themes as rendered on main before
   this decision (f964436d); the test renders them again and every one is
   the same, byte for byte.

6. **`override/` is for data only.** It may hold `btop.theme`,
   `bat.tmTheme`, `gtk4.css`, `gtk3.css`, `zed.json` and `qt.conf`: files
   those apps read as colours and nothing else. Each is used as it is,
   instead of the file made from the colours. Any other file is refused,
   and the theme with it, naming the file and why: Hyprland's and Neovim's
   files are Lua; hyprlock's, foot's, fuzzel's, mako's, fzf's, LazyGit's,
   lazydocker's, mpv's and imv's configs can run commands; qutebrowser's is
   Python; the shell's colours are only ever written by simurvan. An
   override must be a regular file (no link), at most 512 KiB, with no NUL
   byte. Built-in themes carry no `override/`: they render every file
   themselves.

7. **Every string a theme gives is data.** It is refused when the theme
   is read, before any renderer sees it, whatever command reads the theme
   (`apply` included):
   - `name`: a lowercase letter, then lowercase letters, digits and single
     dashes, at most 32;
   - `display_name` (at most 32 characters) and `description` (at most
     60): letters and digits of any script, single spaces, `- , . ( ) ! ?`
     and the zero-width non-joiner; no quote, backslash, `$`, `#`, `;`,
     brace, angle bracket, control character, line break or bidi override;
   - `wallpaper`: a plain `.jpg` name, never a path;
   - pictures in `wallpapers/`: regular files named `<n>-<stem>.jpg`, the
     stem lowercase letters, digits and dashes; anything else there is
     refused.

   The full path of the picture the shell and the lock screen are given
   must also be plain (absolute; ASCII letters, digits and `/ . _ - +`; no
   `..`). A picture under a folder whose path is not, such as a home with a
   space or a `$` in it, is not given (the base colour is shown), and
   `simurvan theme check` says why. The hyprlock wallpaper injection, and
   every injection of its class into any target, cannot be written.

## Alternatives

- **Derive in HSL or by mixing in sRGB.** Lightness in HSL is not what
  the eye sees: a yellow and a blue of the same HSL lightness differ
  greatly in contrast. OKLCH keeps hue steady while lightness moves, so
  "move lightness only" keeps a colour recognisably itself. Rejected.
- **Grow every role, even in the built-in themes.** The built-in themes'
  colours were each picked from their pictures by hand (ADR 0231); growing
  them would change all ten. Rejected: they keep their values and seeds
  are for new themes.
- **Escape each string in each renderer.** It is done already where the
  renderers know to; it fails open when a field or a target is added.
  Refusing the string once, at the door, fails closed. Kept both.
- **Let `override/` take any target.** A theme then carries code (Lua,
  Python, commands bound to keys), which a person sending or receiving a
  theme would not expect. Rejected.
- **Install each built-in picture inside its theme's installed folder.**
  The path in every installed person's `theme.json` and lock screen file
  would change, and every own theme naming `valley.jpg` would lose it.
  Rejected; the repository's layout changes, the installed path does not.

## Consequences

- A theme can be three colours and a mode; it passes the check as it is.
- A theme and its pictures travel together as one folder.
- `simurvan theme check <folder>` checks a theme where it is, the folder a
  pull request adds included.
- A theme whose strings break the rules no longer reads at all, where
  before it read and failed only `check()`; the Themes room leaves it out
  either way, and the command that names it says why.
- `theme list --json` gives `preview` (a full path, or null) beside
  `wallpaper`; the room does not show it yet.
- Not done here: the Themes room showing a theme's other pictures or its
  preview; built-in themes with an `override/`; a command that writes the
  grown colours out into `[colors]` for a theme that is to be sent in
  (`docs/THEMES.md` says how to copy them from `theme render` for now).
- Tests: `crates/simurvan-theme/tests/golden.rs` (byte-identical render),
  `tests/seeds.rs` (seeds of every built-in theme, weak seeds, explicit
  values win), `src/safe.rs` and `src/lib.rs` unit tests (hostile names,
  words, picture names and paths; folders, pictures in order, previews,
  overrides refused by name and reason, links and NUL bytes refused, every
  built-in folder listed with its pictures and every colour written out),
  `tests/builtin.rs` (pictures at 4K in their folders),
  `crates/simurvan-cli/tests/cli.rs` (`theme new` writes a folder and keeps
  a picture; a theme of seeds checks and renders; an override that could
  run is refused; a hostile `--title` writes nothing),
  `crates/simurvan-config` (a `system.toml` may name its owner's theme
  folder), `tests/package_test.sh` (installed folders and pictures),
  `tests/shell_themes_test.sh` (words in every `colors.toml`; the guide).
