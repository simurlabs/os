# ADR 0297: The Wi-Fi panel at a glance

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0197, 0204, 0211, 0289, 0294 (the Wi-Fi panel), ADR 0295 (the panel's own icon), ADR 0296 (the battery at a glance)
- Changes files: `shell/panels/pages/WifiPage.qml`, `shell/components/ToolTile.qml`; tests `tests/shell_wifi_test.sh`, `tests/shell_logic_test.sh`, `tests/panels_e2e_test.sh`, `tests/e2e/panels-guest.sh`

## Context

Saman (2026-12-24, 01:38 to 02:21) asked for the Wi-Fi panel to be made
better, in the calm language of the Battery panel (ADR 0296). In the
panel as it stood the tools' words were small, the network in use was
shown twice (the answer at the top and the first row under Saved), and
the delay and the rates sat as small text beside a pill. Of the proposal
he asked to drop a signal bar under the answer (it said the same as the
Signal tile), to forget the network in use from a ✕ that shows when it
is pointed at, and for that ✕ to be round.

## Decision

1. **The verdict in plain words** under the network's name: a dot and the
   word (Excellent, Good, ...) in the verdict's colour, with no well
   behind it. What it means stays for a screen reader.
2. **Four readings in one row of equal tiles**, as Battery's: the
   signal in percent, the delay to the internet, and the live rates down
   and up. Each a small icon, the value and a quiet word, centred.
3. **The tools as one-line buttons** (`ToolTile.compact`): an icon and
   one word. A tool that holds something shows it in place of its name
   (DNS shows the service in use, Speed its last result); otherwise its
   name (Speed, Share, Details). The keys (S, Q, D, I) work as before.
4. **The network in use is not a row again.** The list shows the other
   saved networks, then the rest; 1 to 9 count from the first of those.
5. **Forgetting the network in use**: pointing at the answer shows a
   round ✕ before the switch, and a click on it forgets the network.
   From the keys, Delete shows the ✕ red and a second Delete within
   three seconds forgets it, as a row's Delete does.

## Consequences

- The panel reads top to bottom: the answer, the numbers, the tools, the
  other networks.
- No new data source: the readings are the ones the panel already read.
- The e2e guest forgets the network by Delete twice on the panel instead
  of 1 and then Delete twice.
