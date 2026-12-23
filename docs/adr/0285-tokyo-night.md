# ADR 0285: Tokyo Night

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0231 (every theme an English name, its own picture), ADR 0283 (a theme is a folder)
- Changes: new `themes/tokyo/` (colors.toml, three pictures); `crates/simurvan-theme/src/lib.rs` (`BUILTIN`, `BUILTIN_PICTURES`); `crates/simurvan-cli/src/appearance_panel.rs` (`THEMES`); `packaging/stage.sh`; `config/system.example.toml`; new `tools/wallpapers/tokyo/`; tests

## Context

Saman (2026-12-23) asked for Tokyo Night as the most beautiful theme of
its kind, with the best pictures: true 4K, not a pixel of loss, every edge
smooth, the colours excellent. He chose bright, joyful dusk scenes over
quiet night ones and over anything neon.

## Decision

1. **Its name** is `tokyo`, one English word like every built-in
   theme's (ADR 0231); it shows as Tokyo Night.
2. **The palette.** Tokyo Night's own colours at the desk: base #1A1B26,
   surface #1F2030, raised #25273A, border #363A58, text #C8D3F5, subtext
   #A9B1D6, muted #8D95C0, accent blue #7AA2F7, cyan #7DCFFF, green
   #9ECE6A, amber #E0AF68; the terminal keeps its red #F7768E and magenta
   #BB9AF7. Only `danger` is lifted a step, to #FB879A: at #F7768E a
   deleted line in the editor's diff read at 4.20:1, and every pair the
   theme check holds a theme to must read at 4.5:1. `simurvan theme
   check tokyo` passes with no exception.
3. **Three pictures of its own**, in the theme's folder in this order:
   a striped sun setting over a lake, with the Simurgh in flight above
   the hills (`1-tokyo-sunset.jpg`, the theme's own picture); the Simurgh
   at the bright heart of a swirl of rose, orchid and violet
   (`2-tokyo-swirl.jpg`); a road winding into the sun between pines
   (`3-tokyo-road.jpg`). Each is installed, as every theme's picture is,
   as `/usr/share/simurvan/wallpapers/tokyo-<scene>.jpg`.
4. **Drawn, not found.** The pictures are drawn by the scripts in
   `tools/wallpapers/tokyo/` at 3840 x 2160 with no source image
   and nothing scaled up: every shape from its exact distance or
   coverage, so each edge is one pixel of soft blend at 4K and never a
   stair; colour mixed in linear light and kept in floats, dithered once
   to 8 bits, so no gradient shows a band; saved as JPEG at quality 95
   with full colour resolution (4:4:4), so the sun's and the road's
   edges keep their colour. The Simurgh is the shell's own
   (`shell/components/art/simurgh.svg`), drawn from its curves at the
   size it is shown. 0.75 to 1.0 MB each.

## Consequences

- Eleven built-in themes. `tests/theme_tokyo_night_test.sh` holds the
  folder, the lists it must be in, and each picture's size and colour
  resolution, read from the file's own header.
- The pictures can be drawn again from their scripts (numpy, scipy,
  Pillow, cairosvg), and changed the same way.
