# 0184. A live ISO that never came up from a USB stick is asked why

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Amends the ISO E2E's USB stick test (`tests/e2e/medium-x86_64.sh`, also
  read by [0175](0175-an-iso-kept-as-a-file-is-attached-again-after-copytoram.md)).
  What it boots, how it judges a stick (the live system's first DHCP
  request) and its time limit are unchanged.

## Context

Main's ISO E2E run 49693248051 (eec79cbd, job 153091345418) failed "Live
ISO: rescue shell, little memory, every USB stick, refusals" with *FAIL
files: the live system never came up*. The `files` stick (the ISO's files
copied onto FAT32, Rufus' ISO mode; OVMF starts the copied Limine) booted:
its screens show the Simurgh from 8 s to 32 s, then at 36 s the installer's
Welcome with *The USB stick could not be verified* in clay (the medium
check's verdict was bad or unavailable within seconds; the CI ISO's normal
word is the amber *not signed by Simurvan's release key*). The screen did
not change again, and no DHCP request was sent in the 420 s the test waits.

The same job passed on PR #265's head d4505d28, #266's head 244271bb and
#267, and `files` passed in all 28 earlier runs of the job since
2026-12-15 08:27 UTC (in 37 to 50 s each, the stick's making included).
Nothing the live ISO boots changed between the last green main (39ac24ca)
and eec79cbd: no file under `iso/` and no medium code; #264 to #266 changed
the installed system's login path and the installer's Disk, How and
Summary screens.

Two things the live system does on its own failed in that boot at once,
the medium check and the network, while the installer ran. Why could not
be read: a firmware boot runs with the stick's own kernel command line, so
the serial log held only the firmware's two lines, and the screens stop at
Welcome. A guess (a USB stick that stalled under the emulated xHCI, udev
waiting on it) could not be told from a real fault in the live system.

## Decision

1. `medium-x86_64.sh` gives each VM a second QMP monitor. When a VM's live
   system never came up, before the VM is stopped, `tests/e2e/qmp_diag.py`
   asks it why through that monitor:
   - D on tty1, the installer's details, which name the medium check's
     verdict and its reason, saved as `NAME-details.png`;
   - Ctrl+Alt+F2, root logged in (the live ISO's root has no password),
     and the boot's journal (`journalctl -b -o short-monotonic`), the
     links (`networkctl list`) and the medium check's word
     (`/run/simurvan/medium`, `/run/simurvan/medium-device`) written to
     the serial console between `E2E-DIAG-BEGIN` and `E2E-DIAG-END`; QEMU
     keeps it in `NAME.log`, uploaded with the screens;
   - that screen saved as `NAME-tty2.png`.
2. The runner's output adds the lines of that answer about the network,
   USB, the stick's disk, SCSI and the medium check (80 at most); the
   whole journal is in the log.
3. Every step is best effort and bounded (about 35 s): a guest that does
   not answer is said to have not answered, and the scenario fails as it
   did. A stick that comes up is never asked.

## Consequences

- When the `files` failure, or any scenario's, comes again, its run says
  what the live system saw: whether the stick went away or stalled, what
  the medium check read, and whether systemd-networkd saw the link.
  Nothing is retried and no limit is raised: a failure still fails.
- This ADR fixes no fault. It is the step before one: the fault behind run
  49693248051 is left open until a run with this answer shows it.
- Tests: `tests/qmp_diag_test.sh` (`qmp_diag.py` against a stand-in QEMU
  monitor: the keys, the lines typed, the two screens, no hang without a
  monitor; the wiring in `medium-x86_64.sh`; this ADR and its changelog
  line), run by the Shell job; fails on main, which has no `qmp_diag.py`.
