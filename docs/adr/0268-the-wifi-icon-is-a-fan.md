# ADR 0268: The Wi-Fi icon is a fan

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0190 (the bar's Wi-Fi cell)
- Changes: `shell/components/WifiIcon.qml`, `shell/components/Icons.js`; `tests/shell_wifi_test.sh`

## Context

Saman (2026-12-23): the bar's Wi-Fi icon should be the filled kind; no
more detail on it than its use needs (no band beside it); and off or
disconnected it should stay the same icon, empty inside, with a line
across it, rather than turn into another drawing. It was three stroked
arcs and a dot, and wifi-off when off.

## Decision

1. **A filled fan**, its point at the bottom: the whole fan faint, so
   its shape always reads, and lit from the point as far as the signal
   reaches (level 1 to 3: radius 7, 11.75, 16.5 on the 24-unit grid).
   Drawn by us, as every icon (ADR 0267).
2. **Off or disconnected: the same fan, its outline alone, and one line
   across it**, top left to bottom right, in the cell's colour.
3. Nothing else on it: the band and the rest stay in the Wi-Fi panel.

## Consequences

- One shape for every state of Wi-Fi on the bar. The old arc paths leave
  Icons.js.
