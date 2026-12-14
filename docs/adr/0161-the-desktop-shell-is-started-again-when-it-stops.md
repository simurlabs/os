# 0161. The desktop shell is started again when it stops

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0036](0036-client-software-rendering-and-draw-watchdogs.md) decision 5 ("It restarts once only"): the restart in software for a shell that draws nothing stays once; a shell that stops after it was on the screen is started again, a bounded number of times
- Builds on: [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (the cover's done mark), [0158](0158-the-idle-lock-is-never-given-up-during-a-session.md) (the same shape for the idle lock)
- Fixes audit RX-UI-11. Does not edit 0036.

## Context

The desktop starts the shell (`qs -p /usr/share/simurvan/shell`) once, at
`hyprland.start` (`hypr/autostart.lua`). `bin/shell-watch` checked only
its first 30 s: when the rail and island were on the screen it exited.
A shell that crashed later stayed gone for the rest of the session: no
rail, no island, no panels, no wallpaper; only Hyprland's keys (the lock
among them) still worked, and nothing said why or how to get it back.

## Decision

1. **Started again, bounded.** Once the shell is on the screen (with the
   GPU, or after the software restart of 0036 decision 5), `shell-watch`
   stays and looks at it every 5 s (`pgrep -u $UID -x -f "qs -p DIR"`). A
   shell that stopped while this Hyprland runs (`hyprctl -j version`) is
   started again the way the software restart starts it (`client-env`,
   output to the journal as `simurvan-shell`), after 1 s, then 2, 4, 8 and
   16 s.
2. **Given up, and said.** A stop that comes when five starts were made
   in the last 10 minutes is not started again: one critical notification,
   "The desktop shell keeps stopping", says it stopped six times and that
   logging out and back in starts it; the journal (`simurvan-shell-watch`)
   says so too. Starts older than 10 minutes no longer count, so a shell
   that stops now and then is always started again.
3. **No second cover.** Every start marks the login's handoff done
   (`$XDG_RUNTIME_DIR/simurvan-handoff-done`), so the shell started again
   never draws the login's cover (ADR 0074).
4. **Others' starts and the session's end.** A shell running again within
   2 s of the stop (started by someone else) is left alone; a Hyprland
   that is gone ends `shell-watch` without a start.
5. **Not a user service.** Considered: `simurvan-shell.service`
   (`Restart=on-failure`), as hypridle (ADR 0158). Not taken here: the
   shell takes its environment from the session and `client-env` (ADR
   0036), its first start is timed against the cover (ADR 0076) and
   watched by `shell-watch`'s software restart; moving it into a unit
   changes all three, for the same outcome.

## Consequences

- A shell crash costs the session a few seconds of no rail and island, not
  the rest of the session.
- A shell that cannot stay up is not started for ever: after the sixth
  stop in 10 minutes the person is told, and the desktop is as it was
  before this decision.
- `shell-watch` lives for the session (a shell process, `sleep 5` between
  looks).

## Test

- `tests/client_env_test.sh`: with stand-ins that keep state, a shell that
  stops once is started again after 1 s, through `client-env`, to the
  journal, the handoff marked done, no notification; six quick stops give
  five starts 1, 2, 4, 8, 16 s apart, then the notification, the journal
  line and exit 1; stops far apart (window 0) are always started again; a
  session that ends starts nothing; a shell started from elsewhere is left
  alone. The existing cases (on the screen, the software restart, nothing
  in software) are unchanged.
- Not run here: a real Quickshell crash in a session (ISO E2E).
