# ADR 0349: The Bluetooth page searches on its own while it is open

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0199, ADR 0212 (opening looks for 30 seconds), ADR 0264 (pairing through the person), ADR 0272 (the icon says searching), ADR 0290 (only what a person needs)
- Changes: `shell/services/BtSearch.qml` (new), `shell/panels/pages/BluetoothPage.qml`, `tests/shell_bt_search_test.sh` (new), `tests/shell_bluetooth_test.sh`

## Context

Saman: the Nearby part of the Bluetooth page said too much. Under the
heading sat "Looking…", a hint to put the device in pairing mode or to
press S, and a count of devices without a name. Nearby should be a plain
list: each device its icon and its name, a click to connect, and a simple
sign while it looks. And the looking should start by itself when the page
opens and stop when it closes, with no button for it.

The page drove the adapter itself: it set `discovering` on opening, ran a
30 second timer, took S to look again, and stopped on closing. After the
30 seconds a device switched into pairing mode never showed; the adapter
turning on while the page was open started a 30 second look, but a
search BlueZ ended on its own stayed ended; and the page stopped a search
it had not started.

## Decision

- One service holds the search: `BtSearch` (a singleton). The Bluetooth
  page holds it when it opens (`hold(root)`) and lets go when it closes or
  hides (`release(root)`). Holding twice is one holder; the search runs
  while anyone holds it.
- It searches only while it is wanted: held, an adapter there and on, no
  pairing question open (ADR 0264), and no device pairing from the panel.
  The moment any of these changes it starts or stops: the adapter turning
  on while the page is open starts it; a pairing pauses it and it comes
  back after.
- It starts a search only when the adapter is not already looking, and
  stops only a search it started, so another program's search is left
  alone.
- A search BlueZ ends by itself while still wanted is started again after
  2 seconds, then twice as long each time up to 30 seconds; a search that
  runs resets the wait. A start BlueZ refuses without a word (an adapter
  just turned on and not ready yet) is asked again on the same pauses: the
  search counts as the service's own only once the adapter says it is
  looking, and a start still on its way when the page closes is stopped
  when it lands. An ask the adapter has not answered within 5 seconds is
  forgotten, so a search another program starts later is never taken for
  the service's own and stopped.
- A new default adapter (a USB adapter plugged in or pulled while another
  stays) starts afresh: the service stops its own search on the old
  adapter if that one is still there, forgets what it asked of it, and
  searches on the new one while the page is open.
- The last holder letting go stops every timer and clears the rest, so
  closing the page while Bluetooth is off never leaves the next opening
  unable to search.
- Timeouts: a pairing that never reports its end holds the search at most
  60 seconds; a page left open searches for ten minutes and then rests,
  to save power, until it is opened again. The old 30 second look and the
  S key are gone.
- Nearby is clean. Each device is its kind's icon and its name; a click
  (or Enter) connects, pairing first. A nearby row speaks only while it
  pairs or just after (Pairing…, Paired, Couldn't pair). While the adapter
  looks, one muted line says "Searching…"; the heading has no note, and
  there is no hint and no count of devices without a name (they are still
  left out of the list).
- Connected cards and the Saved rows are as they were.

## Consequences

- The bar's icon keeps showing the waves while the page searches (ADR
  0272): it reads the same `discovering`.
- With the adapter off the page shows its off state, as before, and
  nothing searches.
- Not checked on real hardware: a real adapter's discovery and real
  devices appearing; the previews use a mock BlueZ.
