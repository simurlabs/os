# 0056. A text login gives a shell: nothing on tty1 starts the desktop that just failed

- Status: proposed (2026-12-06); bug fix found by the 2026-12-06 code audit (SH-H1)
- Date: 2026-12-06
- Amends: [0014](0014-graphical-login.md) (the `~/.bash_profile` start it replaced), [0050](0050-a-login-on-every-screen.md) (what the text login's session is)

## Context

ADR 0050 promises a login on every screen: when the graphical login
cannot come up, a text login on tty1 says why and asks the person to log
in and run `simurvan doctor`. Two things made that login useless on the
very machines it is for:

1. `setup-user` still appended, from before ADR 0014's greetd, a block to
   `~/.bash_profile` that ran `exec start-hyprland` on any login shell on
   tty1. With greetd, no login shell runs on tty1 except at the text login
   (`simurvan-text-login.service`, agetty), which comes exactly when the
   desktop could not start on this screen. The person logged in, the same
   Hyprland started on the same GPU and failed again (or hung with the
   keyboard held), and the shell it replaced was gone.
2. The greeter's own text login ran `agreety --cmd` with the desktop
   session (`bin/session`, Hyprland): the same loop, by design.

The only way out was another VT (Ctrl+Alt+F2), which nothing on the
screen said.

## Decision

1. **Nothing in a person's files starts the desktop.** greetd starts it
   (ADR 0014). `setup-user` no longer writes the block, and removes it
   when it is exactly the block it wrote; a block the person changed is
   theirs and is left alone. A `~/.bash_profile` that is a symlink is not
   touched.
2. **Machines installed before this get the same on upgrade.** The
   `simurvan` package's `post_upgrade` runs `setup-user
   --drop-desktop-start` for each person (uid 1000 to 59999) whose
   `~/.bash_profile` has the block, as that person (`runuser`): root
   never writes in a person's home, where a symlink could point anywhere.
3. **The greeter's text login runs a text session.** `bin/text-session`
   starts the person's own login shell (from the password database, else
   bash) and says, above the prompt, how to try the desktop anyway
   (`/usr/share/simurvan/bin/session`).

## Consequences

- At either text login, a login gives a shell, where `simurvan doctor`
  runs, as the note says. Trying the desktop again is the person's choice,
  one command.
- `tests/iso_test.sh` proves the old block started the desktop at a tty1
  login and that, after `--drop-desktop-start`, the login gives a shell,
  the person's own lines are kept in order with the file's mode, a changed
  block and a symlink are left alone, and a rerun changes nothing; the
  package runs it as each person; the greeter runs the text session. The
  ISO E2E (`gpu-guest.sh`: login-fallback, gles2, watchdog) checks on a
  real install that agreety runs the text session and that the installed
  person's login shell on tty1 returns a command's output.
- The aarch64 screenshot VM (`tests/e2e/shot-guest.sh`), which has no
  greetd, starts its desktop by a `~/.bash_profile` line of its own.
