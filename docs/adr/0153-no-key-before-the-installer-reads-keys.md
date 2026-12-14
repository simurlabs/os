# 0153. No key before the installer reads keys

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Builds on: [0022](0022-native-installer.md) (the installer's interface
  on the console, and the ISO E2E that drives it).
- The ISO E2E flake "Install from the ISO and test the installed system"
  (run 49190381809 for PR #238, attempt 2; attempt 3 passed unchanged).

## Context

The ISO E2E drives the installer's interface by typing on its console:
`tests/e2e/iso-live.sh` starts `simurvan-installer` on tty2 or tty3 with
`openvt` in the background, and the runner (`qmp_shots.py`) types what the
guest's `E2E-KEYS` lines say. The first key of each run was sent after a
fixed pause: 6 s (`tui "E2E-KEYS {ret}" 6`, `tui "E2E-SHOT ..." 6`) or
8 s (`w` for Wi-Fi, `r` for repair).

Before its first frame the installer reads the machine: it releases what
a cut-off install left behind (`steps::release_previous`), finds the
disks, gathers the hardware report, loads the time zones and keyboards.
Then, once the console is raw, it throws away every key already waiting
(`discard_typed_ahead`, `tcflush`), so a key pressed during boot, or an
Esc left by an earlier run, never acts on a screen nobody has seen.

That reading takes as long as the machine is slow. In attempt 2 the
second guided run started right after the cut-off install, on a busy
2-CPU runner: the Enter sent 6 s after the start arrived before the
installer was up and was thrown away. Every later key landed one screen
off: `de` never chose the German keyboard ("the chosen keyboard is not
loaded: keycode 21 = y") and the install never began ("the install did
not begin after Enter on Are you sure"). A longer pause would only move
the line a slow runner has to cross.

## Decision

1. The installer says when it reads keys. Once its first frame is drawn,
   right before it reads its first key, it writes one line to
   `/run/simurvan/install.log`:
   `the interface reads keys on /dev/tty2 (9.3 s after the installer started)`
   (`READS_KEYS`, `first_frame` in `crates/simurvan-installer/src/tui.rs`).
   Once per run; the terminal is the one its standard input is; the time
   is how long the machine took to read. Discarding typed-ahead keys is
   unchanged and happens before the line.
2. `tests/e2e/live-lib.sh` reads that line: `e2e_tui_count TTY` counts
   the lines naming `/dev/TTY`, `e2e_tui_up TTY N` holds once there are
   more than N. Lines of earlier runs and of another console do not count.
3. In `iso-live.sh` every start of the installer (`on_vt`, `on_tty2`)
   counts before it starts the installer and returns only once a new line
   names its console. The first key or screen after a start has no pause
   of its own any more. The wait is bounded (`TUI_UP_SECS`, 120 s, and
   never past the VM's own limit, `e2e_wait`). An installer that exits
   first, or does not come up in time, ends the run at once with its
   screen (`installer-ttyN-not-up.png`), a FAIL line that says which, and
   the installer's stderr; no key is typed.
4. `refuse-live.sh` waits the same way before Welcome's screen and keys,
   and says FAIL if the installer never comes up.
5. The pauses between later keys stay: they are for screens that are
   already reading keys (a redraw, a Wi-Fi scan), not for start-up.

## Consequences

- A run no longer loses its first keys on a slow runner; a fast runner
  types sooner than before (no 6 to 8 s pause per start).
- A slow start is visible: the log says how many seconds the machine took
  to read, and a start that never comes up is a named FAIL with its
  screen instead of keys typed into nothing.
- The installer's log, which goes with every bug report, has one more
  line per run: before the install's own lines, never inside them
  (`e2e_timeline` and the run counts read from `=== install begins`).
- `lowmem-live.sh` types nothing after its start, so its single screen
  keeps its pause.
- Out of scope: the login gate of the same run's attempt 1 (Return to the
  desktop in 4339 ms against 4250 ms on an AMD EPYC runner, ADR 0074) is
  a separate timing question and is not touched here.

## Checked

- `tests/e2e_wait_test.sh`: each of the four starts in `iso-live.sh` is
  run as written with the line after it, on a stand-in clock and a
  stand-in installer that comes up 9 s after its start (as in attempt 2):
  the key or screen follows the installer's line. With the old fixed
  pauses (6 and 8 s) all four fail. An installer that exits first, and
  one that never comes up, end in their FAIL with nothing typed; the
  second only after `TUI_UP_SECS`. `e2e_tui_count` counts only its
  console's lines of this run.
- `cargo test -p simurvan-installer`:
  `the_interface_says_it_reads_keys_once_its_first_frame_is_drawn` fails
  with the log line taken out of `first_frame`;
  `the_log_says_once_per_run_on_which_terminal_the_interface_reads_keys`
  pins the line's shape and that `live-lib.sh` looks for that text.
