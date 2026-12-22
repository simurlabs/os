# ADR 0262: Icons are drawn smooth

- Status: superseded by ADR 0267 (2026-12-23)
- Date: 2026-12-22
- Amends: ADR 0187 (the default renderer for every Shape), ADR 0239 (the bar's Simurgh)
- Changes: `shell/components/Icon.qml`, `WifiIcon.qml`, `SimurghMark.qml`; new `tests/shell_icons_smooth_test.sh`

## Context

Saman, on the first install on real hardware (Acer Nitro 5 AN515-55,
Intel UHD with a GTX 1650, 2026-12-22): the icons look low quality,
"as if pixels were eaten from them": crooked, stair-stepped edges, in the
bar and everywhere else, beside Chromium's icons, which are smooth.

Every line icon of the shell (`Icon.qml`, from `Icons.js`), the Wi-Fi
arcs (`WifiIcon.qml`) and the bar's Simurgh (`SimurghMark.qml`) is a Qt
Quick `Shape`. ADR 0187 left each on Qt's default renderer, because the
curve renderer drew nothing under a software scene graph until a colour
changed. The default renderer triangulates the path and draws it with no
antialiasing unless the whole window is multisampled, which the shell's
windows are not: on a GPU every edge lands on whole pixels, the stair
steps in Saman's photos. A fractional scale (1.25, 1.5) makes it
worse, since a 1.75-unit stroke then falls between pixels. The headless previews ran under a software scene
graph, which paints Shapes through QPainter with antialiasing, so they
never showed it.

## Decision

1. **Every Shape takes the curve renderer on the GPU.** It draws the
   path's curves in a shader and antialiases at the screen's own pixels,
   at every scale, with no layer, no extra texture and no multisampling.
2. **The default renderer stays only under a software scene graph**
   (`GraphicsInfo.api === GraphicsInfo.Software`, ADR 0036), where the
   curve renderer drew nothing (ADR 0187). There QPainter already
   antialiases, so the icons are smooth there too.
3. **A Shape with no edge keeps the default:** `Light.qml`'s soft radial
   light fades to nothing.
4. **Held by two tests.** `tests/shell_icons_smooth_test.sh` reads the
   files: it fails when any Shape in `shell/` (other than the soft light)
   lacks the choice, or takes the curve renderer with no software
   fallback. `tests/shell_icons_draw_test.sh` draws: the real `Icon`,
   `WifiIcon` and `SimurghMark` in a window under Xvfb, grabbed on their
   first frame with no colour changed afterwards, on Mesa's GL and on the
   software scene graph; each of the twelve icons must have ink (none
   blank) and partial pixels on its edges (smooth). On main's components
   it fails all twelve on GL (no partial pixels). The CI job "Quickshell
   shell" runs it (Greptile's review of #319).

## Consequences

- The bar, the panels, the menu, the OSD and the login screen's line icons
  are smooth at 1x, 1.25x, 1.5x and 2x (frames:
  `docs/design/icons/smooth-icons.png`, before and after, rendered on
  Mesa's GL and on the software scene graph).
- The login screen's `Glyph.qml` (a Canvas) and the logo's SVG images were
  already antialiased and are unchanged.
- Not measured on the Nitro 5 yet: confirmed there after the update.
