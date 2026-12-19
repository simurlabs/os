# 0009. An update journal, recovered at boot

- Status: accepted
- Date: 2026-11-27

## Context
ADR 0008 undoes an update that fails while `simurvan update` is running. It
did not cover the update that never gets to fail: power lost in the middle
of pacman, a kernel panic, `kill -9`, Ctrl+C. The next boot then started a
half-upgraded system and nothing knew it, until something broke. A review
also found error paths after pacman that left the update in place
unverified (a failed after snapshot, a failed snapshot comparison), a
`/boot` copy that a crash between two renames could lose, and a health
check that skipped a desktop program whose file the update had deleted.

Stronger isolation was considered: installing into an inactive root
(A/B subvolumes) and switching at boot. It would change the installer, the
boot entries and ADR 0008's rollback, and it still needs to know whether
the last switch finished. A journal is needed either way, so it comes
first; A/B stays open for later, on its own ADR.

## Decision
`simurvan update` writes its phase (started, pre-taken, pacman, applied,
verified, undoing, finished) to `/var/lib/simurvan/update/journal` before
every step, with an atomic, synced write. Once pacman has started, no
failure returns without either a verified update or an undo; a failure the
undo cannot fix leaves the journal at `undoing`.

`simurvan update --recover` acts on an unfinished journal: before pacman,
close it; verified, keep it; anything else, undo back to the pre snapshot
(taking an after snapshot of the broken state when there is room, or
comparing against the live system when there is none). Every undo step is
idempotent, so a recovery that is itself cut off is finished by the next.
`simurvan-update-recover.service` runs it at boot before logins; a new
update refuses to start while the journal is unfinished.

Amended 2026-12-19: a recovery at boot that fails or times out (a full
disk can stop both the after snapshot and the undo) no longer lets the
login screen start. The journal stays unfinished, and a desktop session
would go on writing under `@`, which the next recovery compares with the
pre snapshot and may take back. The unit's `ExecStopPost=`
(`login-fallback recovery`) then marks
`/run/simurvan/login-root/recovery-failed`, which greetd's drop-in takes as
a condition not to start, and starts the text login on tty1 (ADR 0050)
with what happened and how to repair it: `sudo simurvan update --recover`,
then restart; `simurvan doctor` and `simurvan rollback --list` when that
fails too; and, at the person's own risk, how to start the login screen
anyway. Nobody is locked out: the text login takes the person's own
password and gives their shell, where sudo works. The mark is in `/run`,
so every boot tries the recovery and the login screen again; a recovery
that succeeds removes it.

The journal lives in `@`. The snapper filter
`/etc/snapper/filters/simurvan.txt` keeps snapper from comparing or undoing
it (update refuses to run without the filter), and `simurvan rollback`
deletes the copy a restored snapshot carried. The pre snapshot is taken
before its number is written, so a Simurvan snapshot only ever holds the
harmless `started` state.

Health is judged against the system before the update: problems that
existed already are warnings; anything new is a reason to undo. Core
programs (pacman, snapper, systemd, simurvan) are always required, desktop
programs when they were installed before; a missing one is a failure.

## Consequences
- An interrupted update is undone at the next boot, without the user.
- Two more system files to install (the filter and the service); the ISO
  and `install.sh` do it, and `simurvan doctor` checks both.
- A machine whose last update was cut off and whose undo keeps failing
  needs a manual rollback; the message names the snapshot. Until it is
  repaired it starts at the text login, not the login screen (amended
  2026-12-19); `tests/login_fallback_test.sh` covers the mark, the text
  login's words and the units.
- Tests: every journal phase has a recovery test; failure points are
  injected at each step of the update, the undo and the `/boot` copy; the
  QEMU e2e cuts the power (sysrq b) in the middle of pacman and checks the
  next boot.
