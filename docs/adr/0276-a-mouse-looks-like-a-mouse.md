# ADR 0276: A mouse looks like a mouse

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0212 (the Bluetooth panel's device kinds)
- Changes: `shell/components/Icons.js` (`mouse`); `tests/shell_bluetooth_test.sh`

## Context

Saman (2026-12-23): the Bluetooth panel should be refined so a person
understands at a glance what is what. With a mouse and a phone both in
the list (a real list drawn from BlueZ under python-dbusmock), the two
glyphs were the same tall rectangle: the mouse's line in its middle did
not tell it from the phone's line at its foot.

## Decision

The mouse is its body with its two buttons: the square outline (square
corners, as every shape in the shell), a line down the middle of its top
third and a line across under the buttons. The phone keeps its narrower
body and the mark at its foot.

## Consequences

- Mouse and phone read apart at 16 and 20 px.
- `tests/shell_bluetooth_test.sh` fails while the mouse lacks its buttons
  or draws as the phone.
