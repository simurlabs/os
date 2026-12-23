# ADR 0279: Wi-Fi rows show the fan

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Changes: `shell/components/WifiRow.qml`; `shell/panels/pages/WifiPage.qml`; `shell/services/WifiRows.js` (`levelOf`); `shell/components/SignalBars.qml` removed; `tests/shell_wifi_test.sh`; `tests/shell_logic_test.sh`

## Context

Saman (2026-12-23): the Wi-Fi panel drew each network's signal as
stepped bars, a second picture for the same thing the bar draws as a
fan (ADR 0267, 0268). He asked for the bar's own Wi-Fi icon beside each
network, at each network's real signal, and nothing more (no band
numbers).

## Decision

Each row draws `WifiIcon`, the bar's fan, filled to its network's own
signal with the bar's thresholds (`WifiRows.levelOf`: 67 % and up
strong, 34 % and up fair, else weak, the same as `Status.wifiLevel`).
The network in use at the head of the panel shows the same fan, larger,
in the accent. `SignalBars`, used nowhere else, is removed.

## Consequences

- One picture for Wi-Fi signal across the bar and the panel.
- Tests: `tests/shell_logic_test.sh` (the levels), `tests/shell_wifi_test.sh`
  (the rows and the head use the fan, no stepped bars left, the levels
  match the bar's).
