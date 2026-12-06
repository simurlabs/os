# 0055. The login's safety net trusts nothing of the greeter's: root keeps its own directory

- Status: proposed (2026-12-06); bug fix found by the 2026-12-06 code audit (SH-C1)
- Date: 2026-12-06
- Amends: [0050](0050-a-login-on-every-screen.md) (decision on `/run/simurvan/login`), [0052](0052-the-firmware-framebuffer-when-the-gpu-cannot.md) (where the display fallback's ask is kept)

## Context

ADR 0050 gave the login's safety net one directory, `/run/simurvan/login`,
made by greetd's drop-in for the user `greeter`, so that `bin/greeter`
could record its login there. The root half of the same script
(`login-fallback watch`, `issue`, `display`) wrote into that directory too,
with plain `>` redirects: the watch's `reason`, the text login's record
(`state`), its screen (`text-login.issue`), and the display fallback's ask
(`display-asked`). It read `reason` back from there and put it on the
screen, and read `cause` from the greeter's record and passed it to
`simurvan machine display-fallback`.

The directory is owned by `greeter`, not sticky, so the kernel's
`fs.protected_symlinks` does not apply in it. Code running as `greeter`
(any bug reachable from the login screen: Hyprland, Quickshell, Qt, Mesa)
could plant `text-login.issue -> /etc/profile.d/zz.sh` and a `reason` with
lines of its own, then simply not record a login. 90 s later root wrote
the note, with those lines, through the symlink: a shell script every
login shell runs, root's included. A symlink to `/etc/fstab` or
`/etc/shadow` alone made the machine unbootable or locked everyone out.
That is the greeter account becoming root.

## Decision

1. **Two directories, one owner each.** `/run/simurvan/login` stays the
   greeter's, for its own record only. Root's files are in
   `/run/simurvan/login-root` (0755, root): the watch's reason, the text
   login's record and screen, the display fallback's ask. agetty's issue
   file is read from there.
2. **Root writes only into a directory that is its own.** Before any
   write, `login-fallback` checks that the directory and the one it is in
   are real directories (never symlinks) of its own user that no one else
   can write; anything else is refused and said in the journal, and the
   text login still comes, without its screen's text. Each file is
   written whole to a new temporary file of its own (`mktemp`) and renamed
   over its name, so no file is ever half written and nothing already
   there is ever written through.
3. **From the greeter's directory root reads one record, as untrusted.**
   Only a regular file (never a symlink, FIFO or device), at most 4 KiB,
   read with a 2 s bound, so a planted FIFO cannot hold the watch. Of its
   fields root acts on one: a display cause, and only `no-display` or
   `gles-below-3`; any other value asks for nothing. `display` checks the
   cause again before it runs anything.
4. **The reason on the screen is root's own.** It comes from root's
   directory (the watch wrote it) or from greetd's own result; never from
   the greeter's.
5. **doctor reads root's record first**, then the greeter's: root's exists
   only when the text login took tty1, whatever the greeter recorded
   before.

## Consequences

- The greeter account can no longer write a single byte of root's files.
  What it can still do is what its own job lets it: record a login, or a
  text login with one of the two display causes (as the greeter, which
  draws the login screen, is the one that knows it). At worst a compromised
  greeter gets the firmware's framebuffer from the next boot, which `sudo
  simurvan machine display-retry` undoes; for `no-display`, `display` also
  checks for a picture itself first.
- `tests/login_fallback_test.sh` plants each attack (symlinks for the
  screen, the reason and the ask; a crafted reason; an unknown cause; a
  record that is a symlink, then a FIFO; a directory others can write; a
  symlink for root's directory) and holds every one refused. The ISO E2E
  (`gpu-guest.sh`, case login-fallback) checks root's files are root's, 0755
  and 0644, and that nothing of root's is in the greeter's directory.
