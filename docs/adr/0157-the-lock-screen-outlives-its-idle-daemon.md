# 0157. The lock screen outlives its idle daemon, and a dead one can be started again

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0132](0132-the-lock-never-waits-on-hypridle.md) (where the idle lock's hyprlock runs; the Lock key on the lock screen)
- Fixes audit RX-UI-1. Does not edit 0132.

## Context

hypridle runs its `lock_cmd` as a child (`/bin/sh -c`), so the hyprlock of
the idle lock and of the lock before a sleep the system starts (the lid,
the power key) ran in the cgroup of `simurvan-hypridle.service`. systemd
stops every process of a unit's cgroup when the unit stops or is
restarted (`KillMode=control-group`, the default; systemd.kill(5)). A
hypridle that crashed while the screen was locked was restarted
(`Restart=on-failure`) and its lock screen was killed with it.

A killed lock screen is not an unlock: Hyprland keeps the session locked
and shows its "lock screen died" screen. With
`misc:allow_session_lock_restore` off (Hyprland's default), Hyprland
refuses every new lock client for that session (Hyprland PR #7511), so
neither the restarted hypridle nor `bin/lock` could bring one back, and no
key works on that screen. The only way back in was a TTY.

## Decision

1. **The idle lock's hyprlock runs in a scope of its own.** `lock_cmd` is
   `pgrep -u "$(id -u)" -x hyprlock >/dev/null || systemd-run --user
   --scope --collect --quiet -- hyprlock`. The scope is a transient unit of
   the person's user manager holding only hyprlock; hypridle's unit can
   stop, crash or restart without touching it. It still names hyprlock, so
   hypridle's `inhibit_sleep` (2, auto) still holds a sleep until the
   session is locked. `bin/lock` is unchanged: it starts hyprlock from the
   desktop's own session (`setsid -f`), never from hypridle's unit.
   Not chosen: `KillMode=process` on the hypridle unit. It leaves the lock
   screen in hypridle's cgroup, where systemd counts it as the unit's
   left-over process when the next hypridle starts, and systemd.kill(5)
   advises against it. A scope says what the lock screen is: a process of
   the session, not of the idle daemon.
2. **Hyprland lets a new lock screen take over a locked session.**
   `look.lua` sets `misc.allow_session_lock_restore = true`. A lock screen
   that died for any reason (a crash, the OOM killer, a killed scope) can
   be replaced, and the session stays locked meanwhile.
3. **The Lock key works on the lock screen.** `MOD+CTRL+L` is bound with
   `locked = true` and runs `bin/lock`, which starts hyprlock only when this
   person's own is not running. On a working lock screen it does nothing;
   on the "lock screen died" screen it starts a new one.
4. **No lock passes a grace period.** hyprlock takes its grace period only
   from `--grace` (its default is 0); a lock screen started over a locked
   session with a grace period would let any key unlock it. Neither
   `lock_cmd` nor `bin/lock` passes one, and `tests/lock_test.sh` holds that.

## Consequences

- A hypridle that crashes or is restarted while locked leaves the lock
  screen up. A lock screen that dies is restored with one key, or by the
  next idle lock, without a TTY.
- The scope belongs to the user manager, so it ends with the person's
  last session like every other user process.
- Not covered here: a Hyprland that restarts in safe mode after a crash
  (audit RX-UI-2) needs its own decision.
- `tests/lock_test.sh` runs the idle lock's `lock_cmd` against a stand-in
  `systemd-run` and holds the restore option, the locked bind and the
  absence of a grace period. A real crash of hypridle while locked is not
  exercised in CI (no session there); it needs a machine or the ISO E2E.
