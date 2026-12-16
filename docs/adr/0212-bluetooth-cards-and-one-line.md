# ADR 0212: Bluetooth shows connected devices as cards and says the one thing that matters

- Status: proposed (2026-12-17)
- Builds on: ADR 0199 (the Bluetooth panel), ADR 0200 (how panels answer a person), ADR 0208 (quieter panels), ADR 0211 (Wi-Fi in words)

## Context

Saman (2026-12-17) asked for the panels to be redesigned one by one in
the draft PR that prepares the desktop shell, Bluetooth after Wi-Fi. The
panel listed every device as a row of the same weight; the battery was a
long bar; a battery running out was only a colour; looking for devices
waited for S; devices nearby that show only an address were hidden
without a word; and a device paired from the panel stayed silent until
Enter was pressed again.

## Decision

1. The answer stays first ("2 connected", "Nothing connected", "Bluetooth
   is off"). Under it one line says what matters most now: a connected
   device whose battery is at 20% or under, the lowest first ("Sony
   WH-1000XM5 is at 18%. Charge it soon."), else where the sound plays
   (the PipeWire default sink, matched by its BlueZ address or, failing
   that, its name). When this computer is visible, a second line says
   under what name; hidden, the quiet default, goes unsaid.
2. Connected devices are cards, two to a row (an odd last card takes the
   whole row): the kind's icon, the name, and the battery as ten square
   cells with the percent, or the kind in a word when it has none. A low
   battery takes the warning colour on its cells and edge. The card the
   sound plays on says so. Left and Right walk between cards.
3. Paired devices are headed Saved; a chosen row says what Enter does.
4. Opening the panel looks for devices for 30 seconds, counting down in
   the Nearby heading; S looks again or stops. Looking stops when the
   panel closes, as before.
5. Devices nearby that give no name of their own, or only an address, are
   counted on one line ("and 2 devices without a name"), not listed.
6. A device paired from the panel connects right after pairing.
7. The words and their rules live in `shell/services/Bt.js`, plain
   functions tested without Quickshell or BlueZ.

## Consequences

- The panel answers "what is connected and what needs me" at a glance.
- Looking on open costs radio time for 30 seconds each opening; it ends
  on its own and when the panel closes.
- `tests/shell_bluetooth_test.sh`, `tests/shell_logic_test.sh` and
  `tests/shell_hci_test.sh` hold it; three earlier expectations changed
  (the 6 px bar, Look toggling discovery directly, "Hidden from other
  devices").
- Not checked on real hardware or with PipeWire; previews use a mock BlueZ.
