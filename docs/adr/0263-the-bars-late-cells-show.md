# ADR 0263: The bar's late cells show

- Status: proposed (2026-12-22)
- Date: 2026-12-22
- Amends: ADR 0187 (the Bluetooth cell and the system tray, loaded late)
- Changes: `shell/bar/Bar.qml`, `shell/bar/BluetoothCell.qml`, `shell/bar/Tray.qml`; new `tests/shell_bar_late_cells_test.sh`

## Context

Saman, on the first install on real hardware (Acer Nitro 5 AN515-55,
2026-12-22): Bluetooth is not on the bar, though the machine has an
adapter (hci0) and the Bluetooth panel works. The system tray never
showed either.

Both cells are loaded a moment after the bar, so a missing BlueZ or
D-Bus never holds the first frame (ADR 0036, 0187). Each `Loader` took
its width from the loaded cell, `item && item.visible ? item.implicitWidth : 0`,
and was visible only with a width. In Qt Quick `visible` is the
effective visibility: an item inside a hidden parent reads false, whatever
it asked for. The Loader starts hidden (no item, width 0), so the cell
read false, the width stayed 0 and the Loader stayed hidden: a loop with
no way out, on every machine. The headless previews had no Bluetooth
adapter and no tray app, so a hidden cell was what they expected.

## Decision

1. **A late cell says whether it has anything to show** in its own
   `shown` (Bluetooth: an adapter; the tray: an app in it), and sets
   `visible: shown`.
2. **The bar sizes each late Loader by `item.shown`**, never by an
   item's `visible`.
3. **Held by `tests/shell_bar_late_cells_test.sh`**: it reads the files,
   then runs Bar.qml's own Loader lines with a stub cell under Qt's qml
   runtime and needs the cell's width. Before this change the run gave 0.

## Consequences

- Bluetooth shows on the bar wherever there is an adapter, and the tray
  wherever an app sits in it, a moment after the bar is up, as ADR 0187
  meant.
- A new late cell must say `shown`; the test fails on a Loader in the bar
  sized by `item.visible`.
