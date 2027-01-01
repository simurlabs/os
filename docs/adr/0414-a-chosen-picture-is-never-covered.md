# 0414. A chosen picture is never covered by the theme's moving wallpaper

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0355 (moving backgrounds: which film a picture plays), ADR 0363 (the picture under an opaque moving layer is not drawn)
- Builds on: ADR 0195 and 0231 (the chosen picture), ADR 0399 (a theme's own film belongs to its own picture), ADR 0405 (the wallpaper changer tries a picture on the desktop)

## Context

Saman, on his own Tokyo Night (a `loop.mp4` in the theme's folder, four
pictures), chose `3-snow-gate.jpg` in the wallpaper changer and on the
Appearance page. `simurvan appearance get` kept it, but the desktop did
not change; after the shell restarted the chosen picture showed for a
moment, then the theme's moving wallpaper covered it again.

The desktop (`shell/bar/Wallpaper.qml`) draws `MovingWallpaper` over the
picture with the picture shown. `MotionLogic.films()` played the
picture's own film (by its stem), else the theme's own film, whatever the
picture; `MotionLogic.kind()` drew a theme's shader over any picture.
Once the film or shader was drawn it covered the whole screen, and the
picture under it was not drawn at all (ADR 0363). So any theme with a
moving background covered every picture chosen or tried: the choice was
kept and never seen. `background::Plan::films_for`, the same choice in
Rust, had the same fallback. ADR 0399 had already said, for `theme
check`, that the theme's own film belongs to the theme's own picture
alone.

## Decision

1. The theme's own film or shader plays only over the theme's own
   picture: the picture the theme itself shows (`Theme::wallpaper_path`),
   or its colour when it has none. The plan says which it is
   (`background.picture` in the shell's theme file, `Plan::picture`).
2. A picture with a film of its own (`backgrounds/loops/<stem>.*`) still
   plays that film, whoever chose it.
3. Any other picture, another of the theme's or one's own, chosen on the
   Appearance page or tried in the wallpaper changer, is shown still: no
   film, no shader, nothing over it.
4. One rule in both languages: `MotionLogic.films()`/`kind()` and
   `Plan::films_for`/`is_own_picture`, held by
   `tests/theme_motion_test.sh` and
   `crates/simurvan-theme/tests/motion_background.rs`.

## Consequences

- Choosing or trying a picture shows it at once on every theme, moving or
  not; choosing the theme's own picture again brings its moving wallpaper
  back.
- The shell's theme file carries one more field, so every built-in
  theme's rendered `quickshell` file changed (`tests/golden.tsv`).
- The Display panel's small picture, the lock screen's and the login's
  still are unchanged: none draws the moving wallpaper.
