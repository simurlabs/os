# 0199. Bluetooth, plain and whole

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Third of the panels Saman asked on 2026-12-16 to be each their own,
  keyboard first and full of their own details, in the plain style he
  approved for Sound (ADR 0198): a first look says what is what.

## Context

The Bluetooth panel showed paired devices and a scan list as list rows,
with a battery only as text on a connected device. Trust, being visible
to other devices, and what kind each device was could not be seen or set
from the keyboard.

## Decision

1. Three groups: connected devices first, then paired, then nearby. A
   device moves between them as it connects or disconnects, and the
   keyboard follows it.
2. One row per device: an icon for its kind (headphones, speaker, mouse,
   keyboard, phone, or Bluetooth), its name, and one quiet word
   (Connecting…, Pairing…, Not trusted). A connected device with a
   battery shows the percentage and a clear 6 px bar, as the sound bars;
   20 percent or less is drawn in the warning colour.
3. Under the title, how others see this computer: "Visible as …" or "Not
   visible to others".
4. Keys: Enter connects or disconnects (a new device is trusted and
   paired first), T trusts or stops trusting, Delete forgets, S looks for
   devices, V makes this computer visible. Looking stops when the panel
   closes.

## Consequences

- Batteries of headphones and mice are seen at a glance.
- Rename and audio profiles are not here yet: rename needs a text field
  in the row, profiles need PipeWire's card profiles; both left for later.
- Measured headless (pixman, 11 runs each, `open bluetooth` until the
  first pixel changes): 225 ms before, 223 ms after. Not real hardware.
- Previewed against a stand-in BlueZ on a private bus (five devices, two
  with batteries), not a real adapter.
- Tests: `tests/shell_bluetooth_test.sh` (16 checks, 2 pass before).
