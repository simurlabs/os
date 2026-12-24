# ADR 0304: A Wi-Fi row stays armed when the rows are made again

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0204 (Wi-Fi rows, Delete twice forgets), ADR 0289 and 0294 (the row in use, the live network), ADR 0228 (every panel tested on the installed system)
- Changes files: `shell/components/WifiRow.qml`, `shell/panels/pages/WifiPage.qml`; tests `tests/shell_wifi_forget_test.sh` and `tests/shell_wifi_test.sh` (in CI), and the ISO E2E's own "forget by the panel's keys"

## Context

Delete on a saved network arms its row; a second Delete within three
seconds forgets it. The armed state and its timer lived in the row. The
rows are a Repeater over a list made from the scan and the live network
from NetworkManager (`WifiRows.withLive`), so a new reading of the signal
makes the list, and every row, again. The page finds the chosen network
again by its name and gives it focus, but the new row is not armed: the
second Delete only arms it.

On main the ISO E2E failed this way on 68aebdc and on 64467d3
("forget by the panel's keys: saved: yes"), with the key steps 0.5 s
apart; it passed on 8c684f5 a minute earlier. It is a race with the live
signal, not a change in the panel.

## Decision

The page keeps which network is armed, by its name (`armed` beside
`chosen`), with the three-second timer. A row is armed when its network
is that one; Delete and Escape ask the page (`arm`, `disarm`) and the
row keeps no state of its own. Choosing another row drops it, as focus
leaving the row did before; a row made again for the same network is
still armed. The page's timer is not named `disarm`: inside a row's
handlers that name is the row's own signal, and the timer would never
start.

## Consequences

- The second Delete forgets whatever the live signal does between the
  two presses. Nothing changes for the eye: the row is red while armed,
  as before.
- A row that loses focus to something other than another row (Tab to the
  switch) stays armed until its three seconds end; Delete there does not
  reach it.

## Tests

`tests/shell_wifi_forget_test.sh` runs the real `WifiRow`, its components
and `WifiRows.js` under Qt (qmltestrunner, offscreen), wired as the page
wires them (the lines checked against the page first), with the shell's
singletons stubbed: Delete arms the network in use, the list is made
again as a new live reading makes it, and the second Delete forgets it;
Escape, another row and the timer disarm; any script error in the wiring
fails it. `tests/shell_wifi_test.sh`: the row keeps no armed state or timer and
asks the page; the page keeps it by name, three seconds, and drops it for
another row. The ISO E2E's panel test presses 1, Delete, Delete on the
installed system and checks the network is gone.
