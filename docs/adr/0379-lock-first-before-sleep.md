# ADR 0379: The lock screen first: nothing slow before it, so a sleep never outruns it

- Status: proposed (2026-12-30; review of the shell and themes, finding UI-20, with UI-22 and UI-25)
- Date: 2026-12-30
- Builds on: ADR 0157 (the idle lock in its own scope), ADR 0218 (Hibernate), ADR 0243 (the lock screen's guard), ADR 0326 (the fingerprint), ADR 0334 (codes copied from notifications), ADR 0357 (the lock screen's still)
- Changes: `system/usr/share/simurvan/bin/lock` (hyprlock first; the still and fprintd after it is up, in the background), `system/usr/share/simurvan/bin/lock-fingerprint` (`refresh`; `ready` reads the answer kept), `system/usr/share/simurvan/hypr/autostart.lua` (`lock-fingerprint refresh` at login), `system/usr/lib/systemd/logind.conf.d/simurvan.conf` (new: `InhibitDelayMaxSec=10`), `shell/services/Fingerprint.qml` (refresh when the list changes), `shell/services/Notifications.qml` (a code copied through standard input; the state folder 0700), `tests/lock_test.sh`, `tests/lock_fingerprint_test.sh`, `tests/theme_finish_test.sh`, `tests/shell_clipboard_test.sh`, `tests/shell_notifications_test.sh`, `docs/THEMES.md`

## Context

The lock's guard did two things before it started hyprlock:

- `simurvan theme still`, bounded by 1 s and then half a second to KILL,
  which decodes and writes a picture again after a theme change;
- `lock-fingerprint ready`, which asks `fprintd-list`, bounded by 2 s.
  fprintd starts on that call (D-Bus) and finds its readers over USB,
  which can take more than a second.

So hyprlock could start 2.5 to 3.5 s after the request. Two things wait on
it:

- The Power panel's Sleep and Hibernate (`lock --suspend`) wait 3 s for
  the lock screen and then say "Sleep cancelled". Safe, but the laptop
  stays awake in a bag.
- A closed lid: logind starts the sleep, hypridle's `before_sleep_cmd`
  asks for the lock and hypridle holds the sleep until it is up, but
  logind lets it hold for only `InhibitDelayMaxSec`, 5 s by default.
  With hyprlock's own start and a retry, the machine could sleep before
  the lock screen covered it, and the desktop showed on waking until it
  did.

Both waits were for things the lock screen does not need right then: the
still is already there (made when the theme is applied at login and at
each theme change), and whether a finger is set rarely changes.

## Decision

1. **hyprlock first.** Between the guard's start and hyprlock there is
   only reading two small files (the way that drew last, the fingerprint
   answer) and writing the config copy. The lock screen shows the still
   made last; with none, the theme's picture, else its colour, as before
   (the theme file names the still only while it is there, ADR 0357).
2. **The rest once it is up, in the background.** Once Hyprland reports
   the session locked (the same check Sleep uses), the guard makes the
   still again (at a low priority, bounded by 5 s now that nothing waits
   for it) and asks fprintd again. Both are for the next lock. The guard's
   locks are closed in that work, so it never holds the next lock back.
   A lock screen that never comes up gets none of it.
3. **The fingerprint answer is kept.** `lock-fingerprint refresh` asks
   fprintd (2 s at most) and writes `yes` or `no` to
   `$XDG_RUNTIME_DIR/simurvan/fingerprint` by rename;
   `lock-fingerprint ready` only reads it and never asks fprintd. It is
   asked at login (with the desktop's other helpers, after the cover),
   after each lock screen is up, and when the Fingerprint room's list of
   fingers changes. With no answer kept yet, the lock is the password
   alone that time.
4. **logind holds a sleep for up to 10 s** (`InhibitDelayMaxSec=10` in
   `/usr/lib/systemd/logind.conf.d/simurvan.conf`), so a slow lock screen
   start (a retry the other way, a busy GPU) still covers the screen
   before a lid's suspend. 10 s, not more: a hung lock screen never keeps
   a closed laptop awake for long. To change it, a file of the person's
   at `/etc/systemd/logind.conf.d/simurvan.conf` replaces this one, or a
   drop-in whose name sorts after `simurvan.conf` (`zz-local.conf`) wins:
   logind reads the drop-ins in name order and the last value wins, so
   `90-local.conf` would be overridden.
5. **Sleep's own wait is unchanged**: `lock --suspend` still suspends only
   once Hyprland holds the session locked, else it says "Sleep cancelled".

Two small fixes from the same review ride along:

6. **A code copied from a notification goes through standard input**
   (UI-22): `Notifications.copy` hands it to the Clipboard's writer, the
   one every other copy uses, instead of `wl-copy -- CODE`, whose command
   line every account on the machine could read in `/proc` for as long as
   wl-copy served it.
7. **The notification history's folder is 0700** (UI-25):
   `~/.local/state/simurvan` is made and set to 0700 before the history
   (up to 100 message bodies) is written, as the Clipboard does for its
   own folder.

## Consequences

- Lock, Sleep and a closed lid show the lock screen as fast as hyprlock
  starts; neither the still nor fprintd can hold it up.
- After a theme change made in another way than `theme apply`, or a new
  frame the shell drew since, the first lock shows the still before; the
  next one shows the new one. Applying a theme makes the still at once,
  so a theme change is seen at the next lock.
- A finger set outside the Fingerprint room (`fprintd-enroll` in a
  terminal) counts from the lock after next, or after the next login.
- A finger taken away by hand may leave one lock screen saying the reader
  can be touched; the password works as always.
- `logind.conf.d` is read when logind starts: the new limit holds from
  the next boot.
- Tests: `lock_test.sh` adds a still that takes 1 s and a reader that
  answers in 1.5 s, and checks that Sleep suspends in under a second,
  that hyprlock starts before the still is made and before fprintd is
  asked, and that the suspend waits on neither; a lock screen that never
  comes up makes and asks nothing. `lock_fingerprint_test.sh` checks that
  `ready` reads the answer kept and never asks fprintd, even with a
  reader that hangs. `theme_finish_test.sh` checks the still is made
  after the lock screen started.
- Not measured on hardware: hyprlock's own time to its first frame, and
  a real lid close with hypridle and logind (VM tests have no lid).
