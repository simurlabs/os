# ADR 0284: The bar's icons, one size

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0187 (the bar's cells), ADR 0268, 0269, 0270, 0272 (the shell's own icons)
- Changes: `shell/services/Theme.qml`; `shell/bar/Bar.qml`, `BluetoothCell.qml`, `Tray.qml`; `shell/components/WifiIcon.qml`, `SoundIcon.qml`, `BluetoothIcon.qml`, `BatteryIcon.qml`; tests

## Context

Saman (2026-12-23): the icons at the bar's end should be a little
smaller, and all of them exactly the same size and in step.

They were not. The line icons (display, notifications, the toggles,
updates) were drawn at 16 px, play at 14, the tray at 16, and the
shell's own icons (Wi-Fi, sound, Bluetooth, battery) at 20, the battery
26 units wide on a 24 grid, so its cell was wider than the others.
Even at one size the shell's own icons would not match: each fills its
grid differently (the Wi-Fi fan reaches past both sides, the speaker
stops short of the right), while every line icon keeps to 2 to 22.

## Decision

1. **One size.** `Theme.barIcon` is 16, and every icon at the bar's end
   takes it: the line icons, play, the tray's, and the shell's own.
   16 is whole pixels at scales 1, 1.25, 1.5 and 2. No cell pads itself
   apart (the updates cell's 13 is gone), so every icon cell is as wide
   as the next.
2. **One ink box.** Each of the shell's own icons says its ink on its
   grid, stroke included (`ink`), and with `fit` is drawn as large as
   fits one box: as wide as a line icon (2 to 22 with its stroke: 21.75
   units) and as tall as the fitted speaker (16.75 units), the height of
   the status icons' row. A wide glyph (the fan, the speaker, the
   battery) fills its width; a tall one, the Bluetooth rune, fills its
   height. Fitted to the longer side alone, the rune stood a third taller
   than the fan and the speaker beside it and read as the biggest icon
   on the bar (Saman). An icon's `ink` covers every state it draws: the
   rune's box reaches as far as the searching waves on the right and as
   far on the left, so the rune never moves when the dots or the waves
   come. Each is centred in a square of `size`, and its
   strokes are divided by the same factor, so they keep their width on
   screen. The battery is then square like the rest. Elsewhere (the
   Wi-Fi list, the volume OSD) the icons are drawn as before: `fit` is
   off by default.

Measured on the sheet of every bar icon at 32 px: the display icon is 30
x 28 px, the speaker 30 x 24; the fan, the speaker, the battery in every
state are 29 to 30 px wide, the Bluetooth rune 24 px tall, each centred
in its cell within a pixel. On the bar at 16 px, Wi-Fi, sound and
Bluetooth are each 12 px tall on one centre line, the battery 10 (it
was 19 px wide, Wi-Fi 20).

## Consequences

- The bar's end reads as one row of equal icons; the shell's own icons
  are smaller than before, the line icons keep their size.
- A new bar icon takes `Theme.barIcon`, and one of the shell's own takes
  `fit` with its `ink`; `tests/shell_bar_icons_test.sh` reads the files
  and measures the drawn sheet (`tests/fixtures/icons/BarIconsSheet.qml`).
