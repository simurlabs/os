# 0154. A hangup during an update is held, and an update whose pacman began nothing is not undone

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Audit fix RX-SY-1 (high) with RX-SY-13 (low), RX-SY-14 (docs).
- Supersedes [0120](0120-ctrl-c-during-an-update-is-carried-to-its-verdict.md)
  decision 5 for a hangup, and narrows the consequence of
  [0009](0009-update-journal.md) "an interrupted update is undone at the
  next boot, without the user" for an update whose pacman began no
  transaction. Neither body is edited.

## Context

ADR 0120 holds SIGINT and SIGTERM while an update can change the system,
and left a hangup (decision 5) to the journal and the next boot (ADR
0009). A hangup is the common way a terminal goes away: the window is
closed, the SSH link drops. The kernel sends SIGHUP to the terminal's
foreground group. pacman installs the same handler for SIGHUP as for
SIGINT (`src/pacman/sighandler.c`): it finishes a transaction it is
committing, or exits at once when it is not committing yet (still
downloading). `simurvan update`, with SIGHUP's default action, died.

The machine then ran on, for hours or days, with the journal at
`pacman`, the fallback the boot default and nothing guarding a later
plain `pacman -Syu`. At the next boot the recovery service took a post
snapshot *then* and undid `pre..post`: every change made in `@` since
the update, `/etc` edits, service data under `/var/lib` and later pacman
transactions included, before login and without asking. A hangup while
pacman was still downloading had changed nothing at all, and still led
to that undo.

Holding SIGHUP alone is not enough: after a hangup the terminal answers
every write with EIO, and a reader that went away (`| tee log` after
Ctrl+C) with EPIPE. `eprintln!` panics on both, so a message in the held
window would end the run there, journal at `pacman`, with no verdict
(RX-SY-13).

## Decision

1. **SIGHUP is held like SIGINT and SIGTERM** (`interrupt::HELD`), for
   the same stretch (ADR 0120 decisions 1 to 4): before pacman it stops
   the update cleanly ("stopped by a hangup of the terminal (SIGHUP)
   before pacman started; nothing was changed"); once pacman has run the
   update is carried to its verdict in the same run. A process started
   with SIGHUP ignored (`nohup`) keeps it ignored.
2. **Nothing in `simurvan-system` prints with `print!`/`eprintln!`**:
   every message goes through `warn`, which drops a failed write. The
   crate denies `clippy::print_stderr` and `clippy::print_stdout`. What
   the update did is in its journal and its result either way. The CLI's
   update and recovery output do the same (`tell!`; `say!` already
   ignored a closed pipe), so the verdict's exit code is not replaced by a
   panic's 101 after a hangup.
3. **Recovery closes, without an undo, an update whose pacman began no
   transaction.** A journal at `pacman` is undone as before (ADR 0009)
   unless pacman's own log proves nothing was committed since the update
   started: `/var/log/pacman.log` holds a `[PACMAN] Running` line at or
   after the journal's `started` time (so the log is the one pacman
   writes, and pacman ran) and no `[ALPM] transaction started` line since
   then. libalpm writes that line after its download and its
   PreTransaction hooks and before it changes the first package
   (`lib/libalpm/trans.c`, `alpm_trans_commit`). Such an update is
   closed like one stopped before pacman (Recovered `Closed`): the lock a
   killed pacman left is removed, the lone pre snapshot deleted, nothing
   undone. No log, a `LogFile` elsewhere, a log with no pacman run since
   the update started, or any transaction since then (this update's or a
   later one's): the undo runs as before.

## Consequences

- Closing the terminal or losing SSH during `simurvan update` no longer
  leaves the journal for the next boot: the update ends in the same run
  with its verdict, like Ctrl+C.
- A cut-off update (SIGKILL, a power cut, a crash) whose pacman was
  still downloading no longer takes back what was changed in `@` after
  it. One whose pacman committed is undone at the next boot as before,
  with everything changed in `@` since; that remains ADR 0009's answer
  for what cannot be held.
- A PreTransaction hook of another package that changes files runs before
  `transaction started`; such a change is not undone when the
  transaction itself never began. Simurvan's own hooks change nothing
  there that an undo would need (`modules save` keeps a copy of the
  running kernel's modules).
- Test output of `simurvan-system` shows its warnings (libtest captures
  only `print!`-family macros).
- Tests: `update::tests::a_real_hangup_while_pacman_runs_does_not_end_the_update`
  (before: the test binary died of SIGHUP),
  `a_dead_standard_error_does_not_end_an_update_half_way` (before: the
  update's process panicked, exit 101),
  `recover_closes_an_update_whose_pacman_began_no_transaction` (before:
  undone), `only_pacmans_log_proves_that_no_transaction_began`,
  `lib::tests::a_message_to_a_dead_terminal_is_dropped`,
  `interrupt::tests`.
- Not done here: refusing a plain pacman while an update journal is
  unfinished (a PreTransaction hook), and recording the boot an update
  ran in. Both would narrow ADR 0009's undo further; neither is needed
  for the hangup now that it is held.
