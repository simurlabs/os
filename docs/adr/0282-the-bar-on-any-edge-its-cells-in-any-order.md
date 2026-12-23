# ADR 0282: The bar on any edge, its cells in any order

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0191 (the bar goes where it is dragged), ADR 0187 (the bar's cells)
- Changes: `shell/bar/Bar.qml`; new `shell/services/BarOrder.js`; `shell/services/Ui.qml`; `shell/components/BarCell.qml`, `CellFace.qml`, `BarTip.qml`; `shell/bar/Tray.qml`, `TrayMenu.qml`, `BluetoothCell.qml`, `Osd.qml`, `Toasts.qml`; `shell/panels/Panel.qml`, `pages/DisplayPage.qml`; `shell/services/Menu.qml`, `system/usr/share/simurvan/actions.json`; tests

## Context

Saman (2026-12-23): dragging the bar with the mouse does nothing on his
Hyprland desktop. He also wants the bar on the left and the right, and
every part of it movable: Wi-Fi and Sound swapped, the clock to the left
or the right, the workspaces to the middle, with the place it will land
shown while dragging.

Why the drag failed: ADR 0191 decided the new edge from where the pointer
was on the screen, read from the bar's own MouseArea. That works only
while the compositor keeps sending the pointer to the bar once it has
left it with the button held. sway does (seen in the preview harness
with a virtual pointer: the ghost shows and the bar moves); Hyprland, on
Saman's machine, does not, so the bar only ever saw the pointer inside
its own 34 px and never saw a new edge.

## Decision

1. **Four edges.** `Ui.barEdge` is `bottom`, `top`, `left` or `right`,
   kept in `bar.json` with the order. On a side the bar is a column as
   thick as the bar is tall (`Ui.barThickness`): each cell stacks its
   pieces, the clock reads the hours over the minutes, the workspaces
   stack, and words that need width (the project's name, a window's or a
   song's title, the network's name, the date) stay for the top and the
   bottom. A cell's panel opens beside it, centred on it; tips and tray
   menus open toward the desktop (`Ui.barInward`); the lit cell's thread,
   the hairline, the OSD, the notifications and the Display panel's
   picture of the screen follow the edge.
2. **A drag that does not depend on the compositor.** Past 10 px a drag
   on an empty part of the bar shows a window over the whole screen with
   a ghost of the bar on the edge nearest the pointer. That window takes
   the pointer itself, so it follows it wherever the compositor sends it;
   the bar's own MouseArea still follows it where the compositor keeps
   it there. The drag ends where it is let go: the bar's release, the
   first move the ghost sees with the button up, or a click; a right
   click or Esc leaves the bar where it was. Shift+arrows in bar mode and
   the menu (four entries) move it too.
3. **Cells in any order.** Three zones, the start, the centre and the
   end, each a list of cell ids (`BarOrder.js`, plain functions). Every
   cell is made once and placed along the bar by the order; a drag past
   the system's drag distance lifts a cell (it follows the pointer on the
   bar's surface with the accent's line), the others slide to make room
   for the slot nearest it, and an outline marks where it lands; letting
   go keeps that order. Any cell may go to any zone: the clock to either
   end, the workspaces to the middle. A saved order is made whole on load
   (unknown ids dropped, a new cell from an update placed by its
   neighbour), and the menu puts the shipped order back.

## Consequences

- The drag works on Hyprland as on sway; it cannot be seen on Hyprland
  in CI, so the Nitro 5 is the check.
- A click on a cell is still a click; only a movement past the drag
  distance moves it.
- Separators between groups are gone: with any order there are no fixed
  groups to separate.
- `tests/shell_logic_test.sh` runs BarOrder.js (normalize, move,
  slotAt, edgeAt) and checks the bar uses it; `shell_bar_test.sh`,
  `shell_bar_late_cells_test.sh` and `shell_sound_test.sh` follow the new
  structure. Frames: `docs/design/bar/any-edge.png`.
