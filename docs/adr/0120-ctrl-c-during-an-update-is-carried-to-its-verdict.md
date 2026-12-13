# 0120. Ctrl+C during an update is carried to its verdict in the same run

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Audit fix SY-11 (low). Builds on [0009](0009-update-journal.md) (the journal a cut-off update leaves for the next boot), which stays the answer for what cannot be held.
- Does not edit 0009 in place.

## Context

ADR 0009 lists Ctrl+C among the ways an update can be cut off, and the
next boot's recovery as the answer. A Ctrl+C at the terminal goes to the
whole foreground process group: pacman, and `simurvan update` beside it.
pacman finishes a transaction it is committing, or stops and exits 1;
simurvan had no handler and died at once. The journal stayed at
`pacman`, the fallback stayed the boot default, and there was no post
snapshot, no health check and no undo until the next boot, while the
person went on working on a system nothing had checked. A second
`simurvan update` refused until `--recover`. A `systemctl stop` of a unit
running an update (SIGTERM to the main process) did the same.

## Decision

1. **While the update can change the system, SIGINT and SIGTERM are
   held**: from before the journal's first line to the verdict, in
   `update::run`, they are noted, not obeyed
   (`simurvan_system::interrupt::hold`, with `signal-hook`, as the
   workspace forbids `unsafe`). Outside that stretch they keep their
   default action, and a signal the process was started with ignored
   stays ignored (no handler is installed for it).
2. **Before pacman, a held signal stops the update cleanly** at the last
   point where nothing has changed (after the fallback is armed, before
   the journal says `pacman`): the fallback is disarmed, the journal is
   finished as stopped, the lone pre snapshot deleted, and the command
   fails with exit 1 ("stopped by Ctrl+C (SIGINT) before pacman started;
   nothing was changed").
3. **Once pacman has run, the update goes on to its verdict** in the same
   run: post snapshot, health check, kept or undone, the journal
   finished; then simurvan says that the signal came and the update was
   carried to its end. A held-back retry (ADR 0073) is not started after
   one: it would be a second transaction the person asked to stop.
4. **Programs the update runs with their output captured** (snapper,
   btrfs, mkinitcpio, systemctl) start in a process group of their own
   while the signals are held, so a second Ctrl+C does not stop an undo
   half way. pacman stays in the terminal's group: it asks its questions
   there and handles Ctrl+C itself.
5. SIGKILL, a hangup, a power cut and a `systemctl stop` that kills the
   whole unit are not held: the journal and the next boot's recovery
   (ADR 0009) stay the answer for them.

## Consequences

- Ctrl+C during `simurvan update` no longer leaves an unchecked system
  until the next boot; the person sees the verdict before the prompt
  comes back.
- `Exec::interrupted` says whether a held signal came (the real machine
  reads the handlers; a test's script plays one), so the update's tests
  need no real signal; one test sends a real SIGINT to its own process
  while pacman "runs" (before: the test binary died; now the update is
  undone and its journal finished).
- Tests: `update::tests::a_real_ctrl_c_while_pacman_runs_does_not_end_the_update`,
  `a_ctrl_c_while_pacman_runs_is_carried_to_the_undo_in_the_same_run`,
  `a_ctrl_c_before_pacman_stops_the_update_with_nothing_changed`,
  `interrupt::tests`, `exec::tests::a_captured_program_gets_its_own_group_only_while_ctrl_c_is_held`.
- Not proved on a terminal in a VM: the process group behaviour is the
  kernel's (`setpgid(2)`, tty(4) job control), tested here only through
  `/proc/PID/stat`.
