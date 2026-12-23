# ADR 0277: The battery graph shows the day

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0215 (the Battery panel's history)
- Changes: `shell/panels/pages/BatteryPage.qml`; `tests/shell_battery_test.sh`

## Context

Saman (2026-12-23) asked for the Battery panel to be redesigned on
principle. Drawn from a real UPower history (python-dbusmock's UPower on
a private system bus, a day of charge), six hours was a flat line most of
the time: a laptop drains a few percent an hour, so the graph said almost
nothing, and the night on the charger, the part that explains the
percent now, was out of view.

## Decision

The graph shows the last 24 hours, one point each ten minutes (144 from
UPower's `GetHistory`, read once when the panel opens and every five
minutes while it stays open, as before). The time on power stays shaded,
the stop mark stays when the limit is on.

## Consequences

- The day's story is one look: on battery since the morning, the charge
  at night, held at the limit.
- 144 points cost the same single D-Bus call as 120 did.
- `tests/shell_battery_test.sh` fails when the window or the resolution
  changes.
