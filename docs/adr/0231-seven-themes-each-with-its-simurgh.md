# ADR 0231: Seven themes, each with its Simurgh

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0074 (the wallpaper: the theme's base on every screen), ADR 0080 (theme files written at each login), ADR 0195 (a picture chosen on the Appearance page)
- Changes: `appearance.theme`'s default (ADR 0186: `shab` becomes `sunset`); the built-in themes (three become ten); ADR 0074's wallpaper (a theme may name its picture); the Appearance page's theme squares (a grid of four to a row)

## Context

Simurvan shipped three themes (Shab, Chini, Lajvard) and a wallpaper that
is the theme's base colour. Saman asked for a default look that is the
best and most joyful a Linux desktop has, distinct and creative: themes
with high-quality 4K wallpapers, each with the Simurgh in flight (large,
its tail natural, its eye and brow seen, never the system's logo), each
wallpaper with its own palette for the bar, the panels and the terminal.
The default must be easy on the eyes, clean and simple. Not Persian or Iranian in motif: a general look, and
plain English names anyone can say (Saman, 2026-12-18).

## Decision

1. **Seven new themes, each drawn from its picture.** Soar (the Simurgh
   over a sea of cloud at sunset: twilight indigo, sunlit gold, the bird's
   turquoise), Calm (a quiet dusk, one Simurgh far off: low glare for long
   days), Sunrise (sea-teal, honey), Lagoon (lagoon teal, sun gold), Valley
   (night-blue, cornflower, meadow), Dawn (light: pearl dawn, sea-blue
   ink) and Sunset (ember dusk, coral). Each colour was picked from its
   picture and moved in lightness only until it reads at 4.5:1 on every
   background (`simurvan theme check`; the six accents of the Appearance
   page pass on every one of the kind they serve, as before).
2. **The Appearance page offers all ten**, four squares to a row, By hour
   last.
3. **Each new theme names its picture.** `wallpaper = "soar.jpg"` in
   the theme's file: a plain `.jpg` name (checked) in
   `/usr/share/simurvan/wallpapers`, where the package installs
   `wallpapers/`. Each is 3840x2160 (tested), made from generated art
   upscaled four times and given a fine grain: 4K, not native 8K. Each
   is under 1 MiB, as the repository keeps every file outside docs/assets
   (`tests/repo_hygiene_test.sh`): the highest JPEG quality that fits,
   80 to 92. The
   theme's file for the shell (`theme.json`) carries the full path, or ""
   for a theme without one (Night, Porcelain, Lapis keep their colour).
   The desktop shows the picture chosen on the Appearance page, else the
   theme's; the theme's colour is still its first frame and the picture
   fades in once decoded (at once with reduced motion). The page's choice
   reads "The theme's" for a theme with a picture, and its preview shows
   the picture.
4. **Sunset is the default** (Saman, 2026-12-18): a new install, a new
   person and a `system.toml` without a theme get it; the shell's own
   fallback file is `sunset.json`. Night, Porcelain and Lapis stay, chosen
   as before; By hour is still Porcelain by day and Night by night. The boot
   and login screens keep their night (ADR 0074, 0181): the desktop's
   first frame is Sunset's colour, then its picture. The ISO E2E's
   desktop check reads the Sunset bar, and its login check takes the
   picture, lighter than the login screen with its bird, as the desktop.
   No intro films at this stage.

5. **Every theme has an English name** anyone can say (Saman,
   2026-12-18): the seven above, and Shab, Chini and Lajvard become
   Night, Porcelain and Lapis. Their earlier names still read, from a
   `system.toml` (`appearance.theme`), an Appearance choice or
   `simurvan theme render --theme`, as the theme's name now
   (`simurvan_theme::RENAMED`), so an upgrade never stops on its theme
   (ADR 0064 makes an unknown theme an error). The accents keep their
   names for now.

## Consequences

- Ten built-in themes; every one passes the contrast check and renders all
  six app files (`hypr_lua_check.py`, `package_test.sh` list them).
- The package grows by about 6 MB (seven pictures).
