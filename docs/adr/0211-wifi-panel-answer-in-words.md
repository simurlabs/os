# ADR 0211: Wi-Fi says how good the connection is, in words

- Status: proposed (2026-12-17)
- Builds on: ADR 0197 (the Wi-Fi panel holds the whole network), ADR 0200 (how panels answer a person), ADR 0204 (Wi-Fi rows), ADR 0208 (quieter panels)

## Context

Saman (2026-12-17) asked for the desktop shell's panels to be redesigned
one by one, Wi-Fi first, stronger and more beautiful in both look and use
before anything is tagged. The Wi-Fi panel already held everything (ping,
live speed, DNS, a speed test, a code to share, details), but as numbers
and a column of equal rows: a person had to read "18 ms" and know what it
means, two small boxes split one picture, and the networks were one list
with Saved as a word at the end of a row.

## Decision

1. Under the network's name the panel says, in a word and what it means,
   how good the connection is: Excellent (ready for calls and games),
   Good (fine for browsing and video), Unsteady (pages load slowly, calls
   may stutter), No internet (connected, but the internet does not
   answer), or Checking. A coloured square carries the same answer. The
   verdict comes from the internet ping (average, loss, jitter) and the
   signal; a weak signal (under 35%) costs one step. It is a plain
   function, `shell/services/Quality.js`, tested without Quickshell. The
   numbers stay on the line under it.
2. Down and up are one graph: down a soft filled wave, up a line over it,
   one scale, the two rates under it (`FlowGraph`, one Canvas drawn once
   per reading).
3. The tools are four tiles in one row: Speed (S), Share (Q), DNS (D) and
   Details (I, new). Each shows what it holds now (the last result, the
   DNS in use, the address); its key shows in its corner only once the
   keyboard is in use (ADR 0208). Left and Right walk the tiles.
4. A tile opens its drawer right under the row, one at a time, and its
   edge takes the accent while it is open: Share the code, DNS the
   choices as chips (from the backend's presets, plus Automatic and your
   own; Left and Right step through them, set only where they stop, as
   before), Details two columns. Esc closes it.
5. The networks are grouped: Saved first, then In range, each headed;
   1 to 9 still count across both. An open network says Open.

## Consequences

- The panel answers "is my internet good?" before any number.
- The rows of tools take one line instead of three; the panel is shorter.
- `tests/shell_wifi_test.sh` and `tests/shell_logic_test.sh` hold the
  verdict, the graph, the tiles, the drawers and the groups.
- Not checked on real hardware; previews use stand-in data.
