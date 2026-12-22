# ADR 0271: The Wi-Fi graph keeps its history

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0197 (the Wi-Fi panel's live readings), ADR 0211 (the traffic graph)
- Changes: `shell/services/Net.qml`, new `shell/services/Traffic.js`, `shell/shell.qml`; `tests/shell_logic_test.sh`

## Context

Saman (2026-12-23): the Wi-Fi panel's traffic graph should be real, and
must not start over each time the panel opens. It read the byte counters
only while the panel was open, emptied its history on every open, and
took the bytes between two readings as the speed of exactly one second,
whatever time had really passed (a late timer, a busy shell, a machine
that slept drew a speed nobody saw).

## Decision

1. **Read all the time Wi-Fi is connected**, panel open or not: the
   interface's `rx_bytes` and `tx_bytes` in /sys once a second (two small
   file reads, no process), into the last 40 seconds. The interface comes
   from NetworkManager (Quickshell's Networking), else the link the panel
   read. The shell starts it at load, so the first open already shows the
   last 40 s.
2. **Opening the panel changes nothing.** Only a new interface, or none
   (Wi-Fi off, disconnected), starts the graph over. Where NetworkManager
   knows the Wi-Fi device, its word decides: disconnected is no
   interface, even if the panel read the link before.
3. **The real speed**: the bytes since the last reading over the real
   time between the two readings. A gap over 3 s (a sleep) puts an empty
   point for every second missed, up to the whole window, so old points
   age out by time and the line breaks across the gap instead of joining
   old traffic to new; no speed is invented for it. A reading under 0.2 s
   after the last, or a counter that went back (the interface was reset),
   starts that counter over and draws nothing for it.
4. The rule lives in `Traffic.js`, run by node in `tests/shell_logic_test.sh`.

## Consequences

- The graph is the network's last 40 s as they were, every time.
- Two file reads a second while Wi-Fi is connected, where there were
  none with the panel shut. The link, the pings and the rest still run
  only while the panel is open.
