# ADR 0256: How the bar's cells answer

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Asked by Saman (2026-12-21 15:56, 15:59, 17:04): the hover on every bar
  cell (Wi-Fi, sound, battery, the clock, all of them) very simple, fast
  and clean; the clicked cell's state while its panel is open clean,
  simple and well chosen; delightful, fast and unique; and fast on every
  machine, old and weak ones, virtual machines and software rendering
  included.
- Changes: ADR 0192 point 4 (the open cell's thread and glow), ADR 0187
  (how a panel closes when the bar is clicked), ADR 0190 (the tips' wait
  and bar mode's choice). The bar's layout is unchanged (Saman,
  2026-12-20: the bar is fine as it is).
- Builds on: ADR 0245 (motion on the render thread), ADR 0246 (one
  family), ADR 0247 (the bar's type), ADR 0248 and 0249 (the surface's
  edge).

## Context

Each kind of cell answered in its own way. A bar cell faded its fill to
the theme's `raised` colour in 160 ms on the main thread (a colour
animation), which on most themes is hardly different from the bar and so
read as a late, faint flicker. The launcher used an accent wash, the
workspaces a colour fade, the tray an instant fill and a line always on
its top edge, even with the bar on top. The open cell grew a 2 px thread
by animating its width (a layout change every frame, with an overshoot)
over a gradient glow. Bar mode unfolded by animating every cell's width,
re-laying out the whole row each frame. A tip waited 550 ms on every
cell, even when the pointer ran along the bar reading them. With a panel
open, its window took every click, the bar's too: going from Wi-Fi to
Sound took one click to close and one to open.

## Decision

One language for every cell, drawn by one part, `CellFace`, behind the
cell's content in `BarCell`, the launcher and each tray icon:

1. **Rest.** Nothing behind the cell; its ink is the theme's `subtext`.
2. **Hover.** At once, in the same frame: a quiet wash over the whole
   cell (the theme's text colour at 7%, 6% on a light theme, visible on
   every theme where `raised` was not) and the ink lifts to `text`. A cell
   that opens a panel also shows a 12 px accent tick in its middle, on the
   edge the panel comes from: where the panel will stand. Leaving fades
   the wash and the tick out in `Theme.motionFast` (110 ms).
3. **Pressed.** The cell's content gives to 92% in 60 ms and springs back
   in `Theme.motion` (an `OutBack` curve).
4. **Open.** While the cell's panel is open the wash turns to the accent
   (16%, 12% on a light theme), the ink to the accent, and the tick
   stretches into a 2 px thread across the whole cell, growing out of the
   tick's own width. The panel's card wears the same thread on its edge on
   the bar's side, as wide as the cell and right above it (the cell tells
   `Ui` its width with its middle: `Ui.spanFor`), drawn over the card's
   hairline. Cell and panel read as one piece across the gap. The glow is
   gone. A switch that is on (do not disturb, night light, keep awake)
   wears the same open state, without a panel.
5. **Keyboard (bar mode, SUPER+X).** The cell the arrows are on wears the
   wash and a square 2 px accent ring 3 px inside it, with its letter
   filled as before. Bar mode unfolds in one frame: no cell's width is
   ever animated.
6. **Warning.** The danger wash, always (a muted microphone, a recording,
   a low battery), as before.
7. **Hand-off.** The panel's window lets the bar's strip through: with a
   panel open, a click on another cell opens that cell's panel in one
   click; the old cell's thread fades, the new one's grows, and the card
   arrives over the new cell with the panels' own reveal (ADR 0246). A
   click on a cell with no panel, a workspace, a tray icon or the bar's
   empty part closes the open panel.
8. **Tips.** The first tip still waits 550 ms. Once one has shown, the
   next cell's shows at once while the pointer moves along the bar, and
   the wait comes back 600 ms after the last tip went away (`Ui.tipWarm`).
   A press puts the tip away until the pointer leaves and comes back.
9. **Reduced motion.** Every change is immediate.

The workspaces' hover is the same wash at once; the tray's open line is on
the panel's side like every other cell's.

### The cost, on every machine

- Per cell: three plain rectangles (wash, tick, thread) and a ring that is
  only made visible in bar mode. No layer, no shader, no effect, no
  gradient, no image.
- Motion: only `OpacityAnimator` and `ScaleAnimator`, started from change
  handlers. Nothing is a binding on a value that moves, so no binding is
  evaluated per frame. No cell changes size or place on hover, press or
  open, so the bar's rows never re-lay out; a hover touches nothing in the
  cell beside it.
- With the threaded render loop the animators run on the render thread
  and the main thread is idle while a cell fades. Under software rendering
  (Qt's software scene graph, a virtual machine without 3D) there is no
  render thread: the same animators run on the main thread and change
  only those rectangles' opacity and scale, a handful of float writes a
  frame and no binding or layout; the software renderer repaints only the
  dirty rectangles, about one cell. Arriving is instant, so even a
  dropped frame never delays the answer to the pointer.
- The bar's other script and colour animations are gone too: the
  recording dot breathes with `OpacityAnimator`, the drag ghost moves with
  `YAnimator`, the workspaces' colour fade and bar mode's width slide are
  removed.
- `SIMURVAN_DEBUG_HOVER=<letter>` draws a cell as hovered for the
  previews (a headless compositor has no pointer); it is read once at
  start, and in use it costs one empty-string comparison per hover.

## Consequences

- The open cell is no longer marked by a glow; the thread and the accent
  wash, carried on the panel's edge, mark it.
- Two clicks become one when moving between panels; a click on the bar
  never falls through to nothing while a panel is open.
- Not checked: a GPU, a real screen, a real pointer, a real session or
  real hardware. The previews are the real shell in a headless
  compositor with software rendering, hover forced as above.

## Tests

- `tests/bar_cell_test.sh` (new, in CI): the shell's own `BarCell`,
  `CellFace` and `BarTip` under a real pointer in qmltestrunner (offscreen,
  software scene graph): a hover answers at once with motion on, leaving
  fades to nothing, nothing changes size or touches the neighbour, a cell
  is open exactly while its panel is and only one at a time, one click
  hands a panel over and a cell with no panel closes it, the thread grows
  out of the tick, a press gives and lets go, bar mode rings only its
  choice, tips are warm once one has shown and a press puts one away, a
  preview can hover a cell by its letter.
- `tests/menu_perf_test.sh`: the bar's cells, the launcher and the tray
  answer through `CellFace`; the bar's code has no script, colour or
  layout animation and every Behavior is an animator; no layer, shader or
  effect; no binding reads a cell's moving opacity or scale; in by
  assignment and out by an `OpacityAnimator`; no animated width; the
  panel carries its cell's thread; the panel's window lets the bar
  through while open.
- `tests/shell_bar_test.sh`: the open cell's thread grows on the render
  thread.
