# 0132. The lock never waits on hypridle; hypridle is a user service from the desktop's start

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) decision 6 (hypridle no longer waits for the cover)
- Fixes audit UI-3. Does not edit 0076.

## Context

Every way to lock went through hypridle. `MOD+CTRL+L` and the Power
panel's Lock ran `loginctl lock-session`; hypridle answers that signal
with its `lock_cmd` (`pidof hyprlock || hyprlock`), and its
`before_sleep_cmd` locks before a sleep. hypridle was one of the desktop's
helpers (ADR 0076 decision 6): started only when the shell's cover closed,
or 10 s after the start when no cover came, as a plain process nothing
started again.

`loginctl lock-session` with no listener succeeds and does nothing. So in
the first seconds of a session, and at any time after hypridle died, Lock
and the panel's Sleep (`systemctl suspend`) left the desktop open, and the
person believed it locked.

## Decision

1. **Lock starts hyprlock itself.** `/usr/share/simurvan/bin/lock` starts
   hyprlock in its own session (`setsid -f`, so it outlives the shell that
   ran it) unless this person's own already runs (`pgrep -u` their uid;
   another account's hyprlock on the same machine does not count), and waits up to 3 s for it. Only
   without hyprlock installed does it ask logind (`loginctl lock-session`).
   `MOD+CTRL+L` and the panel's Lock run it.
2. **Sleep locks first.** The panel's Sleep runs `lock --suspend`: it
   suspends only once hyprlock runs, 0.5 s after (hyprlock covers the
   screens on its first frame). When the lock screen does not come up, it
   does not suspend and says so in a notification: an awake machine with
   an open desktop is something the person sees; a sleeping one is not.
3. **hypridle is a user service from the desktop's start.**
   `simurvan-hypridle.service` (`Restart=on-failure`, `RestartSec=1`, five
   tries in 30 s) runs hypridle with Simurvan's config. `hypr/autostart.lua`
   at `hyprland.start`, before the shell: Hyprland's `WAYLAND_DISPLAY` and
   `HYPRLAND_INSTANCE_SIGNATURE` into the user manager, a failed unit from
   an earlier session cleared, the unit restarted (one hypridle per
   Hyprland); stopped at `hyprland.shutdown`. It costs one `systemctl` call
   and an idle process, so the ADR 0076 reason for waiting (the shell's
   first frames) does not apply. The other helpers still wait.

## Consequences

- The lock no longer depends on any daemon being up: a person who locks
  in the first second of a session, or after hypridle crashed, is locked.
- The idle lock and the lock before a sleep the system starts (the lid,
  the power key) still need hypridle; it is now up from the start and
  comes back within a second when it dies. Its `lock_cmd` counts only this
  person's hyprlock too (`pgrep -u "$(id -u)" -x hyprlock`, run by
  hypridle under `/bin/sh -c`). It keeps naming hyprlock rather than
  calling `bin/lock`: hypridle's default `inhibit_sleep = 2` holds a sleep
  until the session is locked only while `lock_cmd` names hyprlock, and
  `bin/lock` without hyprlock asks logind, which would run `lock_cmd`
  again.
- `tests/lock_test.sh` runs `bin/lock` against stand-ins (hyprlock that
  comes up, that never does; none installed) and holds the wiring;
  `tests/hypr_lua_check.py` holds the unit's start at `hyprland.start`,
  before the cover closes.
