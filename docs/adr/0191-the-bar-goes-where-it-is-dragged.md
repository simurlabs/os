# 0191. The bar goes where it is dragged

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): drag the bar with the mouse wherever we
  want: press on it, hold, and take it to the top.
- Builds on ADR 0187 (the bar) and ADR 0190 (bar mode).

## Context

The bar sat on the bottom edge only; moving it meant editing a file, and
everything that opens from it (panels, tips, the tray's menus, the bar
mode strip) assumed it was at the bottom.

## Decision

1. Press on any empty part of the bar and drag: past 10 px a ghost bar
   (a saffron outline over everything, taking no input) shows the edge
   it would land on, the half of the screen the pointer is in, with a
   line saying so. Letting go moves the bar there; Esc-free, nothing to
   confirm.
2. The same from the keyboard: Shift+↑ / Shift+↓ in bar mode (SUPER+X),
   "Move the bar to the top/bottom" in the menu, and
   `qs ipc call shell bar top|bottom`.
3. The edge is kept in `$XDG_STATE_HOME/simurvan/bar.json`
   (`{"edge": "top"}`) and read at start.
4. What opens from the bar opens on its side: panels under a top bar
   and over a bottom one, the tips, the tray's menus and the bar mode
   strip flip with it; the hairline is on the desktop's side.
5. Top and bottom only for now. The left and right edges need the bar
   drawn as a column (cells stacked, titles shortened); that is its own
   change.

## Consequences

- Open apps make room on either edge (the bar's exclusive zone follows).
- The drag could not be driven in the headless test compositor (it has
  no pointer device); the ghost and both edges were rendered, and the
  drag waits on a real machine to be tried.
- Tests: `tests/shell_bar_test.sh` (the anchors follow the edge, the
  drag sets it, the ghost takes no input, the edge is kept, panels,
  tips and menus open on the bar's side; fails on main).
