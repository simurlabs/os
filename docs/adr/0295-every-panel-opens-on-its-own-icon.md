# ADR 0295: Every panel opens on its own icon

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0267 to 0270 and 0284 (the bar's icons), ADR 0287 to 0293 (the panels, only what is needed)
- Changes files: `shell/panels/pages/SoundPage.qml`, `BatteryPage.qml`, `WifiPage.qml`, `BluetoothPage.qml`, `DisplayPage.qml`; `tests/shell_panel_icons_test.sh`, `.github/workflows/ci.yml`

## Context

Saman (2026-12-23, 23:40): each panel should open on its own icon, large,
before its answer: in Sound, the speaker before "62%", in keeping with it.
The first proposal put it on a soft tile of the accent; at 23:45 he asked
for the yellow to go and the icon to be a little larger, and at 23:52 for
the same on every panel.

## Decision

1. The first line of each panel starts with **the bar's own glyph for it**,
   44 px, then 12 px, then the answer as before, the switch at the right
   where there is one:
   - Sound: the speaker, its waves lit with the volume (none, one, two,
     three), outline and cross when muted.
   - Battery: the battery filled to its charge, a bolt on the charger.
   - Wi-Fi: the fan lit to the signal of the network in use, struck
     through with none (the bar's own live state); the quality pill and any line under the name
     line up with the name.
   - Bluetooth: the rune, with its dots while looking.
   - Display: the screen, and beside it the brightness in large type, as
     Sound's level; where the computer cannot set the brightness, the
     screen's name.
2. **In the text's own colour**, with no tile and no accent; grey when
   the answer is (muted, Wi-Fi off or not connected, Bluetooth off or
   nothing connected), red when the battery is low.
3. The icons are the bar's own components (`SoundIcon`, `BatteryIcon`,
   `WifiIcon`, `BluetoothIcon`, `Icon`), so the panel and the bar always
   draw the same state the same way.

## Consequences

- The first line is 44 px tall in every panel.
- Tests: `tests/shell_panel_icons_test.sh` (new, run in CI).
