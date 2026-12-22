# ADR 0268: The Wi-Fi icon says its band

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0190 (the bar's Wi-Fi cell)
- Changes: `shell/components/WifiIcon.qml`, `shell/services/Status.qml`, `shell/bar/Bar.qml`, `shell/components/Icons.js`; `tests/shell_wifi_test.sh`

## Context

Saman (2026-12-23): the bar's Wi-Fi icon should be the filled kind he
saw elsewhere, and show the band the radio is on. The icon was three
stroked arcs and a dot; the band (2.4, 5 or 6 GHz) was only in the
Wi-Fi panel, read while it is open.

## Decision

1. **A filled fan**, its point at the bottom: the whole fan faint, so
   its shape always reads, and lit from the point as far as the signal
   reaches (level 1 to 3: radius 7, 11.75, 16.5 on the 24-unit grid).
   Drawn by us, as every icon (ADR 0267). Off or disconnected stays
   wifi-off.
2. **The band beside it**, small, bold and raised to the top: "2.4",
   "5" or "6", only while connected and only when the link names it.
   A screen reader hears it after the network's name.
3. **Read without a new watcher**: the Wi-Fi panel's own reading while it
   is open, else one `simurvan net link` three seconds after the network
   changes and every 2 minutes while connected (a roam can change the
   band). Never more often; nothing runs while disconnected.

## Consequences

- The bar says the band at a glance. The old arc paths leave Icons.js.
