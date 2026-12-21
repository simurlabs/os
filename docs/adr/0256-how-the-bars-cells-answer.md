# ADR 0256: How the bar's cells answer

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Asked by Saman (2026-12-21 15:56, 15:59, 17:04, 17:26, 17:30): the
  hover on every bar cell (Wi-Fi, sound, battery, the clock, all of them)
  very simple, fast, clean and free of bugs; the clicked cell's state
  while its panel is open clean and simple; fast on every machine, old and
  weak ones, virtual machines and software rendering included. After the
  first previews: the hover is a plain fill and nothing else; the open
  cell keeps its tint and the full accent line along the cell; no line on
  the panel.
- Changes: ADR 0192 point 4 (the open cell's thread and glow), ADR 0187
  (how a panel closes when the bar is clicked), ADR 0190 (the tips' wait
  and bar mode's choice). The bar's layout is unchanged (Saman,
  2026-12-20: the bar is fine as it is).
- Builds on: ADR 0245 (motion on the render thread), ADR 0246 (one
  family), ADR 0247 (the bar's type).

## Context

Each kind of cell answered in its own way. A bar cell faded its fill to
the theme's `raised` colour in 160 ms on the main thread (a colour
animation), which on most themes is hardly different from the bar and so
read as a late, faint flicker. The launcher used an accent wash, the
workspaces a colour fade, the tray an instant fill and a line always on
its top edge, even with the bar on top. The open cell grew its line by
animating its width (a layout change every frame, with an overshoot) over
a gradient glow. Bar mode unfolded by animating every cell's width,
re-laying out the whole row each frame. A tip waited 550 ms on every
cell, even when the pointer ran along the bar reading them. With a panel
open, its window took every click, the bar's too: going from Wi-Fi to
Sound took one click to close and one to open.

Hover also had ways to go wrong: a finger's tap on a touch screen left a
cell lit (a mouse area's hover after a synthesized press), a cell hidden
while pointed at could come back lit, and with two screens the cell of the
open panel was lit on every screen's bar while the panel stood on one.

## Decision

One language for every cell, drawn by one part, `CellFace`, behind the
cell's content in `BarCell`, the launcher and each tray icon:

1. **Rest.** Nothing behind the cell; its ink is the theme's `subtext`.
2. **Hover.** A plain, neutral fill over the whole cell, at once, in the
   same frame (the theme's text colour at 7%, 6% on a light theme,
   visible on every theme where `raised` was not), and the ink lifts to
   `text`. Nothing else: no line, no dash, no mark. Leaving fades the fill
   out in `Theme.motionFast` (110 ms).
3. **Pressed.** The cell's content gives to 92% in 60 ms and springs back
   in `Theme.motion`.
4. **Open.** While the cell's panel is open: the fill tinted with the
   accent (16%, 12% on a light theme), the ink in the accent, and a 2 px
   accent line across the whole cell on the side the panel stands,
   growing from the middle in `Theme.motion`. Only the cell wears the line;
   the panel's surface has none. Every cell with a panel, the launcher
   while the menu is open and a tray icon while its menu is open wear it.
   A switch that is on (do not disturb, night light, keep awake) is
   tinted without a line: it opens no panel. The glow is gone. Hover and
   open are one fill: closing the panel under the pointer turns the tint
   back to the plain fill without a blink, and an open cell fading out
   keeps its tint to the end.
5. **Keyboard (bar mode, SUPER+X).** The cell the arrows are on wears the
   plain fill and a square 2 px accent ring 3 px inside it, with its
   letter filled as before. Bar mode unfolds in one frame: no cell's width
   is ever animated.
6. **Warning.** The danger fill, always (a muted microphone, a recording,
   a low battery), as before.
7. **Hand-off.** The panel's window lets the bar's strip through: with a
   panel open, a click on another cell opens that cell's panel in one
   click and the card arrives over it with the panels' own reveal (ADR
   0246). A click on a cell with no panel, a workspace, a tray icon or the
   bar's empty part closes the open panel.
8. **Tips.** The first tip still waits 550 ms. Once one has shown, the
   next cell's shows at once while the pointer moves along the bar, and
   the wait comes back 600 ms after the last tip went away (`Ui.tipWarm`).
   A press puts the tip away until the pointer leaves and comes back.
9. **Reduced motion.** Every change is immediate.

### Never stuck, never doubled

- Hover is a `HoverHandler` that takes a mouse or a touchpad only: a
  finger's tap runs the cell and leaves no hover. A hidden cell is never
  hovered.
- Whenever a cell is hidden, shown again or made again (the Bluetooth and
  tray cells are loaded later; a cell comes and goes with what it shows),
  its fill and line are set to what its state says at once, with no fade
  left half way (an animator on a hidden item may never run to its end).
- Open is a binding on `Ui.page`: every way a panel closes (its key, Esc,
  a click outside, bar mode, another panel) clears the cell.
- Two screens: the panel tells `Ui` the screen it opens on
  (`Ui.panelScreen`), and only that screen's bar marks the cell; the
  launcher's cell is marked only on the screen with the keyboard.
- A theme change mid-hover changes the fill's colour at once; the fill is
  never left at the old theme's colour.
- Whole pixels: a cell's width is rounded up and the clock centred on a
  whole pixel, and the fill and line are drawn without smoothing, so two
  cells meet without a seam or a doubled edge at a fractional scale.
- Right to left: a cell's states are symmetric; the bar keeps its order.

### The cost, on every machine

- Per cell: two plain rectangles (fill and line) and a ring only made
  visible in bar mode. No layer, no shader, no effect, no gradient, no
  image.
- Motion: only `OpacityAnimator` and `ScaleAnimator`, started from change
  handlers. Nothing is a binding on a value that moves, so no binding is
  evaluated per frame. No cell changes size or place on hover, press or
  open, so the bar's rows never re-lay out; a hover touches nothing in the
  cell beside it.
- With the threaded render loop the animators run on the render thread
  and the main thread is idle while a cell fades. Under software rendering
  (Qt's software scene graph, a virtual machine without 3D) there is no
  render thread: the same animators run on the main thread and change only
  those rectangles' opacity and scale, a handful of float writes a frame
  and no binding or layout; the software renderer repaints only the dirty
  rectangles, about one cell. Arriving is instant, so even a dropped frame
  never delays the answer to the pointer.
- The bar's other script and colour animations are gone too: the
  recording dot breathes with `OpacityAnimator`, the drag ghost moves with
  `YAnimator`, the workspaces' colour fade and bar mode's width slide are
  removed.
- `SIMURVAN_DEBUG_HOVER=<letter>` draws a cell as hovered for the
  previews (a headless compositor has no pointer); it is read once at
  start, and in use it costs one empty-string comparison per hover.

## Consequences

- The open cell is marked by its tint and its own line, no longer by a
  glow; the panel carries no mark of the cell.
- Two clicks become one when moving between panels; a click on the bar
  never falls through to nothing while a panel is open.
- Not checked: a GPU, a real screen, a real pointer, a touch screen, a
  fractional scale, two real screens, a real session or real hardware.
  The previews are the real shell in a headless compositor with software
  rendering, hover forced as above; touch, two screens and hiding are
  checked in the qmltestrunner test.

## Tests

- `tests/bar_cell_test.sh` (new, in CI): the shell's own `BarCell`,
  `CellFace` and `BarTip` under a real pointer and a real touch in
  qmltestrunner (offscreen, software scene graph): a hover is a plain fill
  and nothing else, at once with motion on; leaving fades to nothing;
  nothing changes size (whole pixels) or touches the neighbour; open
  exactly while its panel is, one at a time, with the line, a switch
  without it; every way of closing clears it; hover and open are one fill
  with no blink or grey flick; only the bar of the panel's screen marks
  it; a hidden cell keeps no hover, a fade cut by hiding ends, a cell made
  again draws its state at once; a theme change mid-hover follows; a tap
  leaves no hover; the line grows from the middle; one click hands a
  panel over; a press gives and lets go; bar mode rings only its choice;
  warm tips, a press puts one away; a preview hovers a cell by its letter.
- `tests/menu_perf_test.sh`: the bar's cells, the launcher and the tray
  answer through `CellFace`; no script, colour or layout animation and
  every Behavior an animator; no layer, shader or effect; no binding
  reads a moving opacity or scale; in by assignment and out by an
  `OpacityAnimator`; no animated width; one line, the open cell's own,
  none on the panel; only the panel's screen marks its cell; hover from a
  hovering pointer only, on whole pixels; the panel's window lets the bar
  through while open.
- `tests/shell_bar_test.sh`: the open cell's line grows on the render
  thread.
