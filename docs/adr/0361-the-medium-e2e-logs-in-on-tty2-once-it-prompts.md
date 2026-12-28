# ADR 0361: The medium E2E logs in on tty2 only once tty2 shows its prompt

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0184 (a live ISO that never came up is asked why), ADR 0310 (every stick reaches the disk list), ADR 0319 (the disk check waits for the installer's screen)
- Changes files: `tests/e2e/qmp_diag.py` (`text_rows`, `wait_rows`, `rows_steady`, the plan's two waits), test `tests/qmp_diag_test.sh`

## Context

The "Live ISO" job of ISO E2E failed on 5 of main's last 10 runs (main
e23159d2, run 52334506574, job 161883077325; also a090133c, a23bbbe7,
d89577b8, c0e8225d), always the same way: the `iso-file` stick, the
first scenario of `tests/e2e/medium-x86_64.sh`, "did not say which disks
it offers". Its screens (artifact medium-e2e-screens) show why:

- at 24 s, after Ctrl+Alt+F2, tty2 is blank: no getty yet;
- at 30 s tty2 shows `simurvan login: echo`: the login name is the begin
  mark, then `Password:`, `Login incorrect`, and the next line typed as
  the login name again. `root` never reached it.

tty2's getty is started by logind only when the console is switched
there (autovt), and agetty flushes its terminal's input before it
prints the issue and the prompt. `qmp_diag.py` waited a fixed 3 s after
Ctrl+Alt+F2 and 3 s after the login: on the first boot of the job (a cold
VM) the getty came later, `root` was typed into a terminal nobody read
yet and thrown away, and every line after it was one step off. The
later scenarios, warmer, made it inside the 3 s.

## Decision

- After Ctrl+Alt+F2 `qmp_diag.py` types nothing until tty2 shows its
  prompt: it reads the screen every second (`screendump`, PPM) and finds
  the rows of text on it (`text_rows`: rows of 16 pixels, the console's
  cell, with a pixel far from the screen's commonest colour). The prompt
  is there when two looks in a row show the same rows, at least two (the
  issue line and the prompt), and not the rows of the screen before the
  switch (the installer's, last looked at by the installer wait of ADR
  0319; in the diagnosis, one look just before the switch, after the
  details screen): a look just after the switch can still catch the old
  screen.
- After the login it waits for an answer (two looks in a row with more
  rows than at the prompt), then presses Ctrl+L and types no command
  until the screen is one row of text at the top, two looks in a row:
  only root's shell clears its screen to its prompt alone. A `Password:`
  prompt is one more row too, as a shell's prompt would be, but never
  clears (CodeRabbit on #420), so a login that asks for a password is
  never taken for a shell.
- Each wait is at most `QMP_TTY_WAIT` seconds (60; `QMP_DIAG_PAUSE`
  scales it, 0 in the tests). When that passes it says so on stderr and
  types anyway: the scenario then fails by its own check, with the
  screens to show why, never by a hang.
- The same waits hold in both modes (the disk check and the diagnosis of
  a live system that never came up): both log in as root on tty2.

## Consequences

- The disk check no longer depends on how fast the getty of a cold VM
  starts; a getty that never prompts is named on stderr.
- Reading rows of text, not words, keeps the check independent of the
  issue's wording and the prompt's colours; the disk check's screen now
  shows the commands on a cleared console, without the login's message.
- Not done: reading the console's text through QEMU (no QMP command for
  it); the serial console stays output only.
