# ADR 0261: Automatic power profiles, and the picker in Battery

- Status: proposed (2026-12-22)
- Date: 2026-12-22
- Builds on: ADR 0201 (Battery, calm and whole), ADR 0215 (what the Battery panel says), ADR 0222 (every machine is the same machine: `baseline.conf`), ADR 0036 (Quickshell's PowerProfiles only once the daemon answers)
- Changes: the Battery panel (Automatic, a held pick, performance only where offered), `simurvan power-auto` (new), `simurvan-power-auto.service` (new, enabled by `baseline.conf`), `simurvan status` (`power_auto`)

## Context

Saman (2026-12-22): the Battery panel should offer power saver, balanced
and performance, very clean, and the choice should make itself: low
battery power saver, unplugged balanced, on the charger performance. It
must reach installed machines through a normal update, with nothing to
do by hand.

The panel already chose between the three profiles (ADR 0201), but the
profile stayed wherever it was last put: performance chosen at a desk
kept draining the battery on the train, and nothing eased off when the
battery ran low.

## Decision

1. **One setting, Automatic, on by default.** Where a battery is present
   the profile follows the power: performance on the charger, balanced on
   battery, power saver at 20 percent or less on battery. Low is left only
   at 23 percent (three points of hysteresis) or when the charger comes
   in, so a battery hovering at the line never flips the profile back and
   forth. A machine without a battery has no setting and nothing changes.
2. **It follows changes, not states.** The profile is set when the
   situation changes (plugged in, unplugged, the battery crossing low)
   and at the service's start, never between changes. So a mode picked in
   the panel holds until the next change, with no record of who picked
   what. The panel says so quietly under the modes while a pick differs
   from the automatic choice: "Held until you plug in, unplug or run low."
3. **A small root service, woken by the kernel.** `simurvan power-auto
   watch` (`simurvan-power-auto.service`) listens to the kernel's uevents
   on a netlink socket and reads `/sys/class/power_supply` when a power
   supply changes. Plugged in is what the chargers (`Mains`, `USB`) say;
   where none is listed, a battery that is not discharging. On the charger
   it sleeps until an event; on battery it also reads the battery once a
   minute (two small files), for the drivers that send no event as the
   level falls. Without netlink (a container) it reads once a minute.
   The profile is set with the code `simurvan power-profile` already uses
   (`powerprofilesctl`), after asking which profiles the machine offers:
   where performance is missing (no driver for it on this hardware), the
   charger keeps balanced. A profile that could not be
   set (the daemon not up yet) is tried again on the next reading; one set
   is never set again until the next change. The choice is written to
   `/run/simurvan/power/target` for the panel.
4. **The setting is the machine's.** `/etc/simurvan/power-auto`, `on` or
   `off` (no file is on), as the firmware consent is kept (ADR 0221).
   `simurvan power-auto on|off` needs root; the panel's switch runs it
   through pkexec, which asks the administrator, then restarts the service:
   turned on, it follows the power at once; turned off, it ends and leaves
   the profile as it is.
5. **The panel.** Battery keeps its three choices and offers performance
   only where power-profiles-daemon has it (Quickshell's
   `hasPerformanceProfile`, read once the daemon answers, ADR 0036). Under
   the one line on what the mode does comes the Automatic row, a switch
   like the charge limit's, with its result said on the row and a refusal
   in red. `simurvan status` gives `power_auto: { on, target }` from two
   small files on its fast tick, no process.
6. **On every machine through the update.** The unit ships in the simurvan
   package and `baseline.conf` enables it, so the update that brings it
   enables it on machines installed before (the `units` fact, ADR 0222),
   and a fresh install enables it with the rest of the base set.

## Consequences

- A laptop runs fast at the desk and eases off on battery without anyone
  choosing; power saver comes in at 20 percent, before the battery's own
  warning at 15.
- The service is enabled on desktops too: it reads the supplies once,
  finds no battery and ends.
- On an existing machine the update enables the service; it runs from the
  next boot (an update never starts new services).
- Turning Automatic on or off asks for the administrator's password, as
  firmware updates do: it is a setting of the machine, not of one account.
- The thresholds are fixed (20, and 23 to leave low); a setting for them
  can come later if anyone asks.

- The unit is ordered after no unit of power-profiles-daemon, which waits
  for `multi-user.target` that this unit is wanted by: a daemon not yet up
  is a profile not set, tried again at the next reading. The setting file
  is written mode 0644 whatever root's umask, so the panel can read it.

## Verification

- `simurvan-status` unit tests: each situation's profile; low entered at
  20 and left only at 23, with no flapping between; the charger ends low
  and unplugging above the line is not low; a pick holds while the
  situation holds (the rule engine reports no change); a profile not set is
  tried again once; on the charger only events wake it; performance
  missing stays balanced; plugged in from the chargers, else the battery;
  a change sets the profile and tells the panel; a daemon not answering is
  tried again; off or no battery ends at once; the setting is on unless it
  says off; only power-supply uevents count; `powerprofilesctl list`'s
  headings; chargers online.
- `tests/shell_battery_test.sh` (Automatic, pkexec, the held line,
  performance only where offered), `tests/shell_logic_test.sh`
  (`Battery.held`, `modeLine`), `tests/baseline_test.sh` (every Simurvan
  unit `baseline.conf` enables ships in the package),
  `tests/package_test.sh`, `tests/hardware_later_test.sh` (the unit's keys).
- Previews: the Battery panel against a stand-in UPower and
  power-profiles-daemon on a private bus: on battery with the mode
  following, a held pick, Automatic off, a machine without performance on
  the charger, the row chosen by keyboard, busy, turned off and refused.
- Measured headless (pixman, `open battery` through IPC to the panel's
  first drawn frame, 11 runs each, three rounds): medians 88, 93 and 94 ms
  before, 92, 102 and 104 ms after (the one row more), within the +15 %
  of ADR 0245's gate. Not real hardware.
- Not checked: a real laptop battery and charger, real
  power-profiles-daemon on hardware, and the polkit prompt on a real
  session.
