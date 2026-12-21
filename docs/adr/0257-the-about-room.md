# ADR 0257: The About room

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Asked by Saman (2026-12-21 18:18): the About section made very
  beautiful and better; the system's logo in it at the highest quality,
  with no loss, in a form that stays sharp when zoomed; the system's
  details shown better than a terminal summary does; complete, beautiful,
  clean and our own.
- Changes: ADR 0218 point 4 (what About shows and how).
- Builds on: ADR 0245 (motion on the render thread, square card), ADR
  0246 (one family of panels), ADR 0239 (the Simurgh as the bar's mark).

## Context

About (SUPER+CTRL+O) was a list of nine rows under the name, right-aligned
values in a 440 px card, with no logo. On an installed system it showed
no version at all: os-release names none (`system/usr/share/simurvan/bin/identity`
writes `BUILD_ID=rolling` only), and the version lives in the simurvan
package. It did not say which channel the system follows, which build it
runs, when it was installed or last updated, how much memory and disk are
in use, which screens it drives or the versions of the desktop shell's
runtime and the compositor: the first things a bug report needs.

The logo exists as Saman's vector, `docs/assets/simurgh/simurgh.svg`
(1024 x 1024, a saffron bird on a slate plate with rounded corners), under
its own licence (`docs/assets/simurgh/LICENSE`: redistributed unmodified
as part of Simurvan only). The bar's mark (ADR 0239) is the bird alone,
filled in the theme's colour.

## Decision

1. **The logo is the official vector, as drawn.** `shell/components/art/simurgh.svg`
   is a byte-for-byte copy of `docs/assets/simurgh/simurgh.svg` (a test
   compares the two; the licence lists the copy). It is never redrawn,
   traced, recoloured or replaced by a raster. The full logo, plate
   included, is used on every theme: it carries its own plate, so it reads
   the same on dark and light themes; the one-colour bird stays the bar's.
2. **Sharp at any scale.** `SimurghLogo` hands Qt the logo's size in
   logical pixels as `sourceSize`. For a scalable image Qt multiplies
   `sourceSize` by the window's device pixel ratio and reads the SVG again
   when that ratio changes, so the bird is drawn at exactly the screen's
   pixels: 104 at 100%, 156 at 150%, 208 at 200%. Measured in the preview
   and under qmltestrunner: multiplying it by the ratio a second time
   draws four times the pixels and shrinks them (no sharper, four times
   the memory), and half the pixels is visibly soft. At a fractional scale
   a logical pixel is not a whole screen pixel, and an image between two
   is smoothed across them (the logo measured 16% softer at 150% before):
   the logo is moved by under one screen pixel onto the grid, from its
   place at rest, with the window's own ratio (Quickshell's
   `QsWindow.window.devicePixelRatio`, 1.5 at 150%; `Screen.devicePixelRatio`
   is the whole number above it). Its arrival is one fade and a small grow
   on the render thread, once; none with reduced motion.
3. **The headline.** The logo, the system's name, its version and the
   channel as a small accent chip (Testing, Stable, Nightly), the build
   and the day it was built; "Copy system info" on the far edge, holding
   the keys first.
4. **At a glance.** Memory in use of what is installed, the disk (of `/`)
   in use of its size, each with a thin bar (warning colour from 90%), and
   how long it has been running, as three equal tiles with tabular
   figures.
5. **Two groups.** This computer: computer, processor and threads,
   graphics, every screen on (resolution, refresh rate, scale, make and
   model), firmware, architecture. Software: kernel, desktop shell (the
   system's version and the Quickshell it runs on), compositor (Hyprland's
   version), packages, installed, last update. Name and value rows with
   hairlines between them; a row only when the machine gave its value,
   a group only when it has a row; never "unknown".
6. **One source of truth.** `simurvan system about` (Rust,
   `crates/simurvan-cli/src/about_panel.rs`) reads the new values, each
   cheaply and once: the channel from the first `Server` of the
   `[simurvan]` repository in `/etc/pacman.conf`; the release and build
   from the simurvan package's version in pacman's database (the inverse
   of the PKGBUILD's mapping, `0.1.0alpha1.r1234.gabcdef12` is
   `0.1.0-alpha.1` and `r1234.gabcdef12`), its `%BUILDDATE%`, the count of
   packages and the versions of quickshell and hyprland from the folder
   names, with no program run; `MemAvailable`; when it was installed from
   the installer's mark `/var/lib/simurvan/installed`; the last update
   from `/var/lib/simurvan/update/last-updated`, which an update that
   finished as "updated" writes beside the journal (the journal alone is
   replaced by the next update, one that changed nothing too), else from
   the journal of a system updated before that mark;
   the screens from `hyprctl -j monitors`, only inside the desktop session
   and within the read limit; the project's page from os-release. The
   shell reads it as before (`System.loadAbout`: at session start and when
   the room opens, never on a timer) and `About.js` turns it into words.
7. **Copy system info.** Plain text, one `Name: value` line each, dates as
   `YYYY-MM-DD`, screens as `eDP-1 2880x1920 @ 120 Hz, scale 2, BOE NE135` (make and model last), without
   the computer's name; through `wl-copy` as before. C copies, D runs the
   health check, Tab walks Copy, Health check, Source code.
8. **The Wing look.** Square card (the panel's), the theme's hairline,
   no blur, Inter, no monospace, no capitals, sentence-case group titles;
   right to left with the shell (`Ui.rightToLeft`), the logo on the right;
   square corners.
9. **A square room** (Saman, 2026-12-21 19:25: square-ish, not a long or
   wide card). The card is as wide as it is tall: 720 px, or as much as
   the screen leaves above the bar (less the panel's 48 px of air), never
   under 560; the page is that less the card's 18 px padding on each side.
   Inside it: the logo and headline on top, the three tiles in a row, then
   the two groups side by side (a long value wraps onto a second line),
   then Health check, Source code (only when os-release names an https
   page) and, beside them, one quiet line: free software under the
   GPL-3.0, the Simurgh a trademark of Saman Shirdel. From 1366x768 up it
   all fits in the square; on a screen too short for the square the card
   (and the page in it) is held to what the screen leaves above the bar,
   and the groups scroll under the
   headline and a control that takes the keys is brought into view.

## Consequences

- About shows the version on installed systems again, and what a bug
  report needs in one copy.
- The logo is shipped twice in the repository (the source and the shell's
  copy), kept equal by a test.
- Tests: `tests/shell_about_test.sh` (new, in CI: the code, then
  qmltestrunner offscreen with the software renderer at 1x, 1.5x and 2x:
  the logo drawn at the screen's pixels and on the grid, its sharpness
  measured on Qt's own pictures against the vector drawn four times larger,
  with half the pixels as the control; every row from the stand-in
  machine, missing rows hidden, C and Enter copy the text, Tab order, D,
  right to left, the card's width over its height within 0.9 and 1.1 on
  screens 768 to 2160 tall with everything fitting, two screens included),
  `tests/shell_logic_test.sh` (About.js),
  `about_panel` and `system_panel` unit tests, and an update test (the
  last kept update's mark outlives one that changed nothing).
- Not checked: a real session on real hardware (the values were read on
  stand-in folders and a stand-in machine in the previews), a real
  fractional-scale monitor, `hyprctl` and pacman's database on an
  installed system, the clipboard in a real session.
