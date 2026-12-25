# ADR 0319: The medium E2E's disk check waits for the installer's screen

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0070 (the Simurgh until the installer's first frame), ADR 0184 (a live ISO that never came up is asked why), ADR 0310 (every stick reaches the disk list)
- Changes files: `tests/e2e/qmp_diag.py` (`installer_up`, `wait_installer`), test `tests/qmp_diag_test.sh`

## Context

Since ADR 0310 (main 44fc3442) every scenario of
`tests/e2e/medium-x86_64.sh` failed on main with "the live system did
not say which disks it offers": no `E2E-DISKS-BEGIN` on the serial log
for any stick (ISO E2E run 51667357024 on bc78e1f1, job 159753721590).
The installer's own `--disks` was never reached; not even the `echo`
before it ran.

The check starts once the guest sends its first DHCP request, plus five
seconds. That is before the boot screen hands over: the boot frames of
the same run show the Simurgh until about 28 s, the installer after it.
Until the handover Plymouth holds tty1 in graphics mode with its
keyboard off (`KDSKBMODE K_OFF`, read from evdev instead;
`console-text` undoes it at the handover). With the kernel's keyboard
off no console switch happens: Ctrl+Alt+F2, the login and every line
after it went to Plymouth, which dropped them.

ADR 0184's own diagnosis never met this: it runs only when the live
system never came up, long after the boot screen's 120 s watch has
handed over.

## Decision

- In `QMP_DIAG_MODE=disks`, `qmp_diag.py` types nothing until the
  installer has the screen. It reads the screen every second through its
  own QMP monitor (`screendump`, PPM) and sorts it with
  `check_handoff.kind_of`, the same judge as the boot-frames test. The
  installer has it when two screens in a row are none of the boot's:
  `splash`, `field`, `night`, `black`, `modeset` (one alone could be a
  torn frame).
- At most `QMP_DIAG_WAIT` seconds (150: the boot screen's watch hands
  over at 120 whatever happens). When that passes, it says so on stderr
  and asks anyway, so a guest that never hands over still fails the
  check with its screens kept, never hangs it.
- The test's verdicts (`disks_ok`) are unchanged.

## Consequences

- The disk check asks a live system that can hear it. The Ventoy stick's
  Enter keys still stop first (ADR 0310's `stop_keys`).
- A few seconds more per scenario, bounded.
- `tests/qmp_diag_test.sh`: no key before two installer screens in a
  row; a boot screen that never goes is bounded, said, and asked anyway.
  Both failed before this change.

Not checked: a run on the ISO E2E itself (main's next run is the check).
