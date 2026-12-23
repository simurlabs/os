# ADR 0289: The Wi-Fi panel: only what is needed

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0286 (the panels' pills), ADR 0288
- Changes: ADR 0197, 0204, 0211 (the Wi-Fi panel's layout; the traffic graph is removed), ADR 0279 (the fan in the summary)
- Changes files: `shell/panels/pages/WifiPage.qml`, `shell/components/WifiRow.qml`, `shell/components/ToolTile.qml`; removes `shell/components/FlowGraph.qml`; tests

## Context

Saman (2026-12-23): Wi-Fi as a masterpiece, in the language of the
Battery, Display and Sound panels. It opened on a title with the switch,
the network with its fan, a word and a sentence on quality, a line of
numbers (delay, band, link rate, security), a traffic graph with its
rates, four tiles (Details showing the address), the networks with "In
use", "Open" and "4 near", and a row of key hints. Shown both with a
smoother graph and with none, Saman chose none (18:32).

## Decision

1. **The network, large (26 px), with the switch beside it** (Space, as
   before). No title from the bar. Off, it says "Wi-Fi is off".
2. **One pill says how good it is**: a dot and the word in the quality's
   colour, then the delay ("Excellent · 18 ms"). The sentence on what it
   means is for a screen reader.
3. **No graph.** The live rates, down in the accent and up in the second
   colour, sit beside the pill. `FlowGraph.qml` is removed; `Net` still
   keeps its readings (ADR 0271) for the rates.
4. **No line of numbers.** Band and link rate join Details, with the
   address, gateway, DNS, loss, channel and data used. The line under the
   network shows only when there is something to say: a problem, what just
   happened, a join under way, or "Pick a network".
5. **Tiles** are quiet wells with a hairline; the open one takes an
   accent wash. Details says Show or Hide, not the address.
6. **Networks**: the one in use wears a check and its fan in the accent;
   a lock says secured, no lock says open; words only for what is
   happening (Connecting, Delete again to forget). No count of networks
   near, no key hints row; the keys and their numbers (once the keyboard
   is in use) work as before.

## Consequences

- Tests: `tests/shell_wifi_test.sh`, `tests/shell_hci_test.sh` and
  `tests/shell_logic_test.sh` hold the new layout.
