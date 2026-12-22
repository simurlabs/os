# ADR 0272: The Bluetooth icon says its state

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0187 and ADR 0263 (the bar's Bluetooth cell)
- Changes: new `shell/components/BluetoothIcon.qml`; `shell/bar/BluetoothCell.qml`; `tests/shell_bluetooth_test.sh`

## Context

Saman (2026-12-23), after Wi-Fi, sound and the battery (ADR 0268 to
0270): the Bluetooth icon should change with the state too, connected,
off and the rest, and the number of connected devices beside it should
go. The cell drew the rune when on, another drawing when off, and the
count beside it.

## Decision

1. **One rune in every state**, and what is around it says the state, in
   this order:
   - **off** (the adapter is off): the rune faint, with one line across
     it, as Wi-Fi off (ADR 0268);
   - **connected** (any device): a dot on each side of the rune;
   - **searching** (the adapter is looking for devices): two waves going
     out on its right;
   - **on**: the rune alone.
2. **No number beside it.** The count stays in the cell's spoken label
   and in the Bluetooth panel; the label also says "searching".
3. 20 px like its neighbours, smooth as every icon (ADR 0267).

## Consequences

- The cell is one icon wide in every state.
