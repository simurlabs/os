# ADR 0378: Contrast is checked after the Appearance choices, Glass included

- Status: proposed (2026-12-30; Saman chose the Glass opacity: 85 % on a dark theme, 93 % on a light one)
- Date: 2026-12-30
- Builds on: ADR 0195 (the Appearance page), ADR 0283 (themes grown from seeds and settled), ADR 0371 (Glass and Rounded corners)
- Amends: ADR 0371 decision 2 (the shell's surfaces under Glass were at 70 % and 78 %)
- Changes: `crates/simurvan-theme/src/lib.rs`, `crates/simurvan-theme/src/render.rs`, `crates/simurvan-theme/src/nvim.rs`, `crates/simurvan-theme/src/apps.rs`, `crates/simurvan-cli/src/appearance_panel.rs`, `crates/simurvan-cli/src/main.rs`, `shell/services/Theme.qml`, `shell/services/Appearance.qml`, `shell/launcher/appearance/AppearanceView.qml`, `shell/launcher/appearance/ThemeRoom.qml`, `shell/services/Themes.qml`, `crates/simurvan-theme/tests/golden.tsv`, `tests/shell_appearance_test.sh`

## Context

Every theme is checked before it is worn: each word on each ground at
4.5:1. The Appearance page then puts its choices on the theme, and two of
them changed colours after that check:

- **An accent preset** (TH-1 of the themes review). The six presets were
  picked to read on the ten built-in themes, but a theme of one's own was
  never checked with them. A pale cream light theme that passes the check,
  worn with Saffron, had the accent at 2.93:1 on raised.
- **Glass** (TH-2). The shell's surfaces were 70 % opaque on a dark theme
  and 78 % on a light one, and unfocused windows 90 %, but the check only
  read words on opaque grounds. With a white window or picture behind,
  muted was about 2:1 on every dark built-in and even body text on Calm
  was 4.25:1. Lifting the words alone to pass at 70 % would have made
  muted the same as text and every accent pale.

Two smaller gaps came with them: the focused window's border was never
held to WCAG 1.4.11's 3:1 for what is seen but is not text (TH-9), and the
Themes room kept its own copy of the accent presets (TH-8).

## Decision

1. **The choices are settled like a theme grown from seeds.** `dress`
   puts the choices on, then `Theme::settle_choices` runs the same settle
   ADR 0283 uses: every pair the check holds that does not read has the
   colour that may move stepped in OKLCH lightness, away from its ground,
   until it reads. Each step is made from the colour's own hue and
   chroma before the first one, only its lightness changed, so the hue
   stays and chroma drops only where sRGB cannot hold it at that
   lightness (CodeRabbit on #465; a theme grown from seeds steps from
   where it is, as before). The base, the surfaces and the border never
   move. With a preset, the accent and its soft fill may
   move; with Glass, every word and the terminal's colours may. Only
   what fails moves, so a built-in with a preset and no Glass is worn
   exactly as before (tested).
2. **Glass is checked as it is drawn.** The shell's surfaces are 85 %
   opaque on a dark theme and 93 % on a light one (Saman's choice, from
   70 % and 78 %); the blur stays. With Glass on, the check adds base,
   surface and raised each drawn over white and over black, the worst a
   window or a picture behind can be, at the lowest opacity anything
   wears under Glass: the shell's surfaces or an unfocused window (90 %),
   whichever is lower. So 85 % on a dark theme and 90 % on a light one.
   A blur only evens out what is behind, so it is never worse than this.
   Colours are blended in sRGB bytes, as the compositor does.
3. **One source for the opacities.** The theme crate holds them
   (`GLASS_SHELL_DARK`, `GLASS_SHELL_LIGHT`, `GLASS_WINDOW_ACTIVE`,
   `GLASS_WINDOW_INACTIVE`). The shell's theme file carries
   `glass_opacity` for its variant, which `Appearance.glassy()` and the
   page's picture read (`Theme.glassOpacity`); the Glass block of
   `look.lua` is written from the window opacities. A file written before
   this has no `glass_opacity` and the surface is drawn whole.
4. **The focused window's border is held to 3:1 on the base.** It is the
   accent, so a theme that passes the text check passes this too; the
   check states it so a change to the border cannot slip under it. The
   other windows' border stays the theme's hairline (about 1.2 to 1.7:1):
   it is a quiet line on purpose, and the focused window is what has to be
   found. `Theme::active_border` and `inactive_border` are what the
   Hyprland file is written from, so the check and the output agree.
5. **The Themes room reads the presets.** `simurvan appearance get` sends
   `accents` (id, dark, light) from `ACCENTS`; the room adds the theme's
   own in front and keeps no copy.

## Consequences

- An accent preset reads on any theme that passes the check: on a light
  cream theme Saffron is a darker saffron instead of 2.93:1.
- With Glass on, the shell is less see-through (85 % and 93 %), and a few
  colours are lighter on a dark theme or darker on a light one, only while
  Glass is on. An application window is see-through words and all, so
  every pair an app draws (the terminal's and the editor's words on their
  grounds, the editor's diagnostics on their tints, GTK's, btop's and the
  rest) is checked with both colours at an unfocused window's 90 % over
  white and over black (`drawn_contrast`; Greptile on #465), and settled
  so they read:
  - muted: +0.06 to +0.11 OKLCH lightness on the dark built-ins, -0.03 to
    -0.04 on Porcelain and Dawn;
  - danger the most, for the editor's diagnostics on their tint (Night
    #EC9A79 to #FFAE8D), then turquoise, success and warning on the dark
    built-ins, the accent on Valley, Lapis and Lagoon, and the selection's
    fill (`accent_soft`) a little further from the text; on the light
    ones success, warning, turquoise and Dawn's accent darker;
  - the terminal's colours that follow them, and on Dawn the bright ones.
  Every built-in, with every preset, passes the check under Glass (tested).
- With Glass off and the theme's own accent, every built-in renders as
  before; only the shell's theme file gains `glass_opacity`, so
  `golden.tsv` is made again for the ten `quickshell` targets and no other.
- The settled colours reach every app, not only the shell, since
  unfocused windows are see-through under Glass too.
- The terminal's blue and magenta grown from a theme's own accent are not
  grown again from a preset; they are checked and read as before.
- The Themes room tries a theme on as it will be kept: it renders it
  with `simurvan theme render quickshell --chosen`, which puts the
  Appearance page's choices on it and settles it as `theme apply` does,
  and renders again when the accent, Glass, corners or border change
  (Greptile on #465). Its accent swatches still show a preset as it is
  written, not as settled on the theme in view.
- Rolling back is reverting this change: the page puts the choices on
  without settling, and Glass goes back to 70 % and 78 %.
