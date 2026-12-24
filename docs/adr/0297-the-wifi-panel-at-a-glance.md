# ADR 0297: The Wi-Fi panel at a glance

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0197, 0204, 0211, 0289, 0294 (the Wi-Fi panel), ADR 0295 (the panel's own icon), ADR 0296 (the battery at a glance)
- Changes files: `shell/panels/pages/WifiPage.qml`, `shell/components/ToolTile.qml`, `shell/components/WifiRow.qml`, `shell/components/Feel.qml`; tests `tests/shell_wifi_test.sh`

## Context

Saman (2026-12-24, 01:38 to 02:21) asked for the Wi-Fi panel to be made
better, in the calm language of the Battery panel (ADR 0296). In the
panel as it stood the tools' words were small, the network in use was
shown twice (the answer at the top and the first row under Saved), and
the delay and the rates sat as small text beside a pill. Of the proposal
he asked to drop a signal bar under the answer (it said the same as the
Signal tile), to keep the network in use as its row under Saved, and to
forget it from a round ✕ that shows when that row is pointed at.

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
4. **Forgetting the network in use**: it stays the first row under
   Saved. Pointing at that row shows a round ✕ in place of its check,
   and a click on it forgets the network. From the keys, 1 and then
   Delete twice, as before. The ✕ wears a soft white ring when the
   pointer is on it.
5. **A very soft glass under the pointer**: a Wi-Fi row under the
   pointer is filled with the text's colour at 8 % and edged with it at
   25 %, 1 px, rounded like the fill (`Feel.ring`, only where a row asks
   for it); chosen or armed rows keep their own fill.

## Consequences

- The panel reads top to bottom: the answer, the numbers, the tools, the
  networks.
- No new data source: the readings are the ones the panel already read.
