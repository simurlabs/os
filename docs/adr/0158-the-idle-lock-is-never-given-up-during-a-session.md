# 0158. The idle lock is never given up during a session, and its crash is said

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0132](0132-the-lock-never-waits-on-hypridle.md) decision 3 (the start limit of `simurvan-hypridle.service`)
- Fixes audit RX-UI-3. Does not edit 0132.

## Context

ADR 0132 made hypridle the user service `simurvan-hypridle.service`
(`Restart=on-failure`, `RestartSec=1`) with a start limit of five tries in
30 s, meant for a hypridle whose Hyprland is gone at the logout. A
hypridle that crashed five times in 30 s during a session stayed failed
for the rest of it: only the next desktop's `hyprland.start` clears it.
Nothing said so. logind still suspends on the lid with no hypridle
holding the sleep, so the machine slept and woke unlocked, and the idle
lock never came.

The logout case does not need the limit: the desktop stops the unit at
`hyprland.shutdown`, and a stop ends the restarts.

## Decision

1. **No start limit.** `StartLimitIntervalSec=0`: systemd never stops
   starting hypridle while it keeps failing.
2. **A growing wait.** `RestartSec=1`, `RestartSteps=3`,
   `RestartMaxDelaySec=10` (systemd 254 and later): the first restart
   after 1 s as before, then longer waits up to 10 s, so a hypridle that
   cannot start costs a start every 10 s, and the lid is unguarded at most
   that long once it comes back.
3. **A crash is said.** `ExecStopPost=-/usr/share/simurvan/bin/idle-lock-stopped`
   runs after every stop. A stop the desktop asked for (`SERVICE_RESULT`
   `success`) says nothing; any other shows one critical notification:
   "The idle lock stopped; it is starting again", with what that means and
   that `MOD+CTRL+L` locks now. The next one replaces it (`notify-send -r`,
   the id kept in the runtime directory), so a crash loop is one
   notification, not a stack. The notice never fails the unit (a missing
   notification daemon, a hang of 5 s).

## Consequences

- A hypridle that crashes repeatedly comes back as soon as it can and the
  person is told while it is down.
- The lid can still sleep the machine unlocked in the seconds hypridle is
  down (at most 10 s between tries). Refusing a lid sleep without a lock
  would need a logind inhibitor held outside hypridle; not done here.
- A Hyprland that dies without `hyprland.shutdown` (a crash at the logout
  while the user manager stays, for example with lingering) leaves
  hypridle retrying every 10 s until the manager ends or the next desktop
  restarts it. That is one short-lived process every 10 s.
- `tests/lock_test.sh` holds the unit's restart policy and runs the notice
  for a requested stop, a crash, a second crash (replaced), a link in the
  id's place, and no notification daemon.
