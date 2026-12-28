# ADR 0355: moving backgrounds — built-in shaders, a theme's own films, one decision

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0028 (settings layers), ADR 0074 (the first frame is the base colour), ADR 0135 (reduce motion), ADR 0231 (a theme's picture), ADR 0332 (the shell left alone starts no program), ADR 0354 (theme.json v1, `motion::decide`)
- Changes: `crates/simurvan-theme/src/background.rs` (new), `crates/simurvan-theme/src/{manifest.rs,motion.rs,render.rs,lib.rs}`, `themes/{night,porcelain,lapis}/theme.json` (new), `shell/shaders/{lajvard-night,chini-tiles,abrisham-silk}.frag` (new), `shell/services/{Motion.qml,MotionLogic.js}` (new), `shell/services/Layers.qml`, `shell/settings/wallpaper.json` (new), `shell/bar/{MovingWallpaper.qml,MovingFilm.qml}` (new), `shell/bar/Wallpaper.qml`, `packaging/stage.sh`, `packaging/simurvan/PKGBUILD`, `crates/simurvan-system/src/baseline.rs` (`BASE_TOOLS`), `tests/data/motion_decide.json` (new), `crates/simurvan-theme/tests/motion_background.rs` (new), `tests/theme_motion_test.sh` (new), `.github/workflows/ci.yml`, `docs/THEMES.md`, `docs/CONFIG.md`
- Plugins (planned as 0355 in ADR 0354) move to ADR 0356.

## Context

ADR 0354 gave `theme.json` a background (a still or one of Simurvan's own
shaders) and decided the power rules as one pure function. Nothing drew
it yet. Saman approved (2026-12-28) the three looks and which theme wears
each, the battery rules, a 2.4 s intro on login and on a theme switch,
and, at 12:58/13:02, that a theme folder holding a film plays it with the
same rules, found without being named, so applying one is effortless.

## Decision

1. **One plan per theme, decided in Rust, read by the shell.**
   `background::plan` gives the shell what to draw: a still, a shader (id,
   params, intro style and seconds, period, still_at) or a film, with the
   theme's motion numbers. `simurvan theme render quickshell` writes it
   into the theme file as `background` and `motion`; the shell decides
   nothing about a theme by itself.
2. **Built-ins carry `theme.json`.** `themes/night` wears `abrisham-silk`,
   `themes/porcelain` `chini-tiles` (drawn at ¾, its lines are thin) and
   `themes/lapis` `lajvard-night` (Saman, 12:52). Their colours are the
   `colors.toml` ones exactly (a test holds them equal); the built-in
   theme itself is still read from the binary. The manifests are installed
   to `/usr/share/simurvan/themes/<name>/theme.json` and read from there
   first; a missing, broken or foreign copy falls back to the one built
   into the program. The package renders its theme files with
   `SIMURVAN_SHARE_THEMES` pointing at its own staged copies, so a copy on
   the build machine never leaks in.
3. **Films, found or named.** A folder's `intro.{mp4,webm,mkv}` and
   `loop.*` are the theme's film; `backgrounds/intros/<stem>.*` and
   `backgrounds/loops/<stem>.*` belong to the picture with that stem
   (`wallpapers/1-forest.jpg` is `forest`), so a film follows the picture
   chosen in Appearance. `background.kind: "video"` may name them
   (`intro`, `loop`, inside the folder, one of those endings; a named file
   that is missing is the manifest's error). Links are never films. A film
   comes before a shader: the person put it there. Its still is the
   theme's picture (or `path`), else the base colour.
4. **One decision, one table, two languages.** The Rust
   `motion::decide` and the shell's `MotionLogic.decide` are held to
   `tests/data/motion_decide.json` (most binding first: locked or idle →
   stopped; reduce motion, Motion: Still, power saver → still; on battery
   under the threshold → still; covered or fullscreen → frozen; on battery
   → 5 fps at ⅓; mains → the theme's fps, 15 by default, 30 at most, at
   ½, Chini ¾). A person's "Reduce on battery" off lifts both battery
   rules (power saver still stills). Porting the pure function to JS
   keeps the shell free of a process per decision (ADR 0332); the shared
   table is the one source of truth.
5. **Motion.qml** gathers the facts without starting a program: battery
   and power profile from Status, idleness from the compositor
   (`IdleMonitor`, 240 s, when hypridle dims), fullscreen per screen and
   windows over ≥ 97 % of it from Hyprland's events (toplevels refreshed
   on window events, never on a clock). A locked session hides the layer
   under the lock surface.
6. **The wallpaper layer** (`MovingWallpaper.qml`, over the picture and
   the colour, which stay as the still and the fallback): a
   `ShaderEffect` loading the precompiled `.qsb`, inside an item whose
   `layer.textureSize` is the screen times the decided share, upscaled
   smoothly; a `Timer` at the decided fps writes `time` (never a
   `NumberAnimation`, which would draw at the monitor's rate), only while
   moving and seen; the intro uniform runs 0→1 over the theme's intro
   (2.4 s) on login and on a theme switch, then the loop wraps at its
   period, seamlessly. Still: the frame at `still_at`, drawn once. Frozen
   and stopped: nothing new is drawn. A shader that does not compile, a
   missing `.qsb` or no GPU path leaves the layer hidden: the colour and
   picture are there, as before. The still is grabbed once per theme and
   size to `~/.cache/simurvan/still/<theme>-<W>x<H>.png`.
7. **Films in the shell** (`MovingFilm.qml`): QtMultimedia, muted, the
   intro once, then the loop forever, cropped to fill, paused when
   frozen, unloaded when still or stopped; loaded only through a `Loader`,
   so a system without QtMultimedia, or a film that fails, costs only the
   film (the still shows) and never delays the shell. A film cannot be
   decoded at 5 fps for less, so where the battery rules slow a shader, a
   film shows its still. QtMultimedia and its FFmpeg backend (hardware
   decoding through VA-API where there is one) join the base set
   (`BASE_TOOLS`, until the aarch64 lock carries them).
8. **Shaders built at package time.** `shell/shaders/*.frag` (GLSL 440,
   ported from the approved prototypes; the `.qsb` is never committed) are
   built by `packaging/stage.sh` with `qsb --glsl "100es,120,150" --hlsl
   50 --msl 12`; the package requires it (`SIMURVAN_REQUIRE_QSB=1`,
   makedepends `qt6-shadertools`). CI builds every `.frag` with qsb on
   Arch.
9. **Settings, no menu yet.** The `wallpaper` section (ADR 0028 layers):
   `motion` (`moving` | `still`) and `reduce_on_battery` (default true).
   The menu's controls come with the larger menu work.

## Consequences

- The shell's theme file gains `background` and `motion`, so
  `crates/simurvan-theme/tests/golden.tsv` was made again: only the ten
  `*.quickshell` sums changed; every other target renders byte for byte
  as before.

- Night, Porcelain and Lapis move by default; every other theme is as it
  was. A person adds a film by dropping `intro.mp4`/`loop.mp4` into their
  theme folder and applying the theme.
- Two packages more in the base set (`qt6-multimedia`,
  `qt6-multimedia-ffmpeg`); one more make dependency (`qt6-shadertools`).

## Not done here

- GPU cost is not measured (no GPU or Quickshell where this was built);
  the proposal's numbers are CPU software-rasteriser upper bounds only.
- The lock screen and the login do not read the cached still yet.
- A film dropped into a theme already worn shows at the next apply; live
  folder detection comes with the Themes room menu work. `theme install`
  and `theme new --from` do not carry films yet (the install allow-list
  is unchanged).
