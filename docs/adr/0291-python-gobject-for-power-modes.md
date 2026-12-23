# ADR 0291: Install python-gobject for power modes

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Changes: `crates/simurvan-system/src/baseline.rs` (BASE_TOOLS); `tests/baseline_test.sh`

## Context

On Saman's laptop (2026-12-23) the Battery panel showed no Power mode.
power-profiles-daemon was running, but `powerprofilesctl get` failed with
`ModuleNotFoundError: No module named 'gi.repository'`, so `simurvan
status` read `"power_profile": null` and the panel hid the row (it shows
only once a mode is read). `powerprofilesctl` is a Python script that
needs GObject; Arch does not pull python-gobject in with the daemon.

## Decision

Install `python-gobject` with every system, in `BASE_TOOLS` (not base.txt:
the aarch64 copy does not carry it yet, ADR 0224). A test holds it there.

## Consequences

- Power mode reads and sets again everywhere `powerprofilesctl` is used
  (the panel, `simurvan power-profile`, the automatic profiles, ADR 0261).
- On an installed system: `sudo pacman -S python-gobject`.
