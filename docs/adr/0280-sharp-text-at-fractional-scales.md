# ADR 0280: Sharp text at fractional scales

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Changes: `system/usr/share/simurvan/hypr/look.lua`; `system/etc/fonts/local.conf`; new `tests/fonts_sharp_test.sh` (in CI)

## Context

Saman reported blurry text on his Acer Nitro 5 (2026-12-23). His
`hyprctl monitors`: eDP-1, Chimei Innolux 0x15E7, 1920x1080 at 60 Hz
(its only mode), 340 x 190 mm, scale 1.25 (the scale `monitors apply` picks for its
about 141 dpi). `fc-match` gives Inter. Simurvan set nothing about
how X11 apps meet a fractional scale, and nothing about how fonts are
smoothed:

- Hyprland draws an X11 (XWayland) window at scale 1 and stretches it by
  1.25: every glyph is resampled, so its text is soft.
- With no fontconfig rule, the distro's defaults apply; colour (subpixel)
  smoothing is wrong once a fractional scale moves the pixels (and on a
  rotated screen), and full hinting bends Inter's shapes.

## Decision

1. `xwayland { force_zero_scaling = true }`: X11 apps draw at the
   screen's own pixels and are never stretched. Wayland apps (the shell,
   the terminal, GTK and Qt apps, Chromium and Electron through the Ozone
   hint in `env.lua` and the Chromium flags) already draw at the fractional scale and are not
   touched.
2. Fonts: smoothing on, light hinting (`hintslight`), grayscale
   (`rgba none`, `lcdnone`), for every font, in
   `/etc/fonts/local.conf`.

## Consequences

- Text in X11 apps is sharp; such an app looks a little smaller at 1.25
  (it draws at scale 1). Its own size setting, if it has one, makes it
  larger.
- One smoothing for every font and every app: no colour fringes at any
  scale or rotation.
- `tests/fonts_sharp_test.sh` fails without either; with fontconfig
  present it reads the file through `fc-match` itself.
- Not yet seen on the Nitro 5.
