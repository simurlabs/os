# ADR 0278: Charging three ways

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0215 (the Battery panel's charge limit switch)
- Changes: new `shell/services/ChargeOnce.qml`; `shell/services/Battery.js` (`limitMode`, `limitOptions`, `onceDone`, `limitSaid`); `shell/panels/pages/BatteryPage.qml`; `shell/shell.qml`; `tests/shell_battery_test.sh`; `tests/shell_logic_test.sh`

## Context

Saman (2026-12-23): the charge limit should have three ways, not a
switch. Keeping a laptop at its limit (often 80 %) is best for the
battery day to day, but before a trip a person wants a full charge once,
without having to remember to turn the limit back on.

## Decision

1. **Three choices in one row**, Charging: **Stop at N %** (the battery's
   own end threshold), **100% once**, **Always 100%**. One line under it
   says what the chosen one does ("Back to 80% after the next full
   charge.").
2. **100% once** turns the threshold off through UPower
   (`EnableChargeThreshold false`, polkit, never /sys) and, only once that
   took, leaves a mark in the state folder
   (`$XDG_STATE_HOME/simurvan/charge-once`).
3. **The limit comes back by itself** the next time the battery is full
   (UPower's state FullyCharged, or 99 % and more): `ChargeOnce`, a
   singleton the shell keeps alive from its start, watches UPower's own
   signals (nothing polls), turns the threshold back on and removes the
   mark. The mark outlives a shell restart and a reboot, so the limit is
   never forgotten. Unplugged before full, it waits for the next full
   charge.
4. A refusal (polkit, firmware) is said in red under the row; the row
   waits on ChargeOnce's own state, so a restore running while the panel
   is open holds it too.
5. Nothing can leave the limit off by mistake: when the mark cannot be
   written, the threshold goes back on at once; the restore runs as soon
   as the battery's path is known, so a shell that starts on a full
   battery with the mark still restores; a restore UPower refuses is not
   retried in a loop (the next start or mark tries again), nor is one
   whose mark would not go. Full is read on the battery whose threshold
   changed, not UPower's combined display device, so a second battery
   still at its limit never keeps the first from coming back.

## Consequences

- A full charge before a trip is one press, and the battery is back on
  its limit with nothing to remember.
- Checked under a real UPower (python-dbusmock on a private system bus):
  the mark and the threshold off show as "100% once"; setting the
  battery full put the threshold back on and removed the mark; a shell
  started with the mark on a full battery did the same.
- Tests: `tests/shell_logic_test.sh` (the three ways, when once is over,
  the words); `tests/shell_battery_test.sh` (the row, ChargeOnce kept
  alive, the threshold only through UPower, the mark only after it took,
  no polling).
