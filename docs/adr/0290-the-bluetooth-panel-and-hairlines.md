# ADR 0290: The Bluetooth panel, and hairlines in every panel

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0286 to ADR 0289 (the panels, only what is needed)
- Changes: ADR 0199, ADR 0212 (the Bluetooth panel's layout and words)
- Changes files: `shell/panels/pages/BluetoothPage.qml`; new `shell/components/Hairline.qml`, used in the Battery, Display, Sound and Wi-Fi pages; tests

## Context

Saman (2026-12-23): Bluetooth needs the same renewal. It opened on a
title with the switch, "2 connected" with a line repeating a low battery,
cards two to a row with the battery as ten small cells, saved devices
marked "Not trusted" (a word nobody could act on), a countdown of the
search in seconds and a row of key hints. Then: "parting each section
with a fine line, how would it look?"; shown on Bluetooth, he asked for
it in every panel (18:48).

## Decision

1. **The headline, large (26 px), with the switch beside it.** No title
   from the bar.
2. **Each connected device a card, one to a row** (a name never
   shortens): a quiet well with a hairline edge; its icon inside a ring
   that is its battery (the accent; amber when low; a faint whole ring
   when the device reports none); its name; what it is, or "Sound plays
   here"; and the percent, large. No separate line repeats a low battery.
3. **Saved and nearby devices are plain rows**, with words only for what
   is happening (Pairing, Connecting, Delete again to forget). "Not
   trusted" and "Enter connects" are gone; T still trusts.
4. **Looking** says "Looking…", without counting seconds. Others can still
   read when this computer is visible to them.
5. **No key hints row**; Enter, T, Delete, S and V work as before.
6. **Hairlines** (`Hairline.qml`): one pixel in the border's colour, a
   little lighter on dark themes, fading out at both ends, so a panel's
   parts are parted without boxes. Bluetooth: under the headline, before
   Saved, before Nearby. Battery: before the power mode. Display: before
   brightness (with two or more screens), before the chosen screen's
   settings. Sound: before the devices and sliders. Wi-Fi: before the
   tools, before the networks.

## Consequences

- Tests: `tests/shell_bluetooth_test.sh` (the layout and the hairlines in
  every panel) and `tests/shell_hci_test.sh`.
