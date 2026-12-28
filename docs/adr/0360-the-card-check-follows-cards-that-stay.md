# ADR 0360: the installed system's card check follows cards that stay until closed

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0335 (a notification stays until you close it), ADR 0228 (every panel tested on the installed system)
- Changes: `tests/e2e/panels-guest.sh` (`panel_notifications_a`), `tests/panels_e2e_test.sh` (a drift check, and the guest's notification run against stand-ins)

## Context

Main's ISO E2E failed on every push since ADR 0335 merged with
`PANEL notifications: FAIL 9/10 the card goes when its time is up (6 s)`:
"the card is still up after 20 s". The guest sent a plain notification
(`notify-send -t 6000`) and waited for its card to go by itself. ADR 0335
made that wrong on purpose: a card stays until it is closed (a right
click, its close button, its action, or its sender closing it), so a
message is never gone before it was read, and only a card its sender
marks transient goes by itself (`Notify.timeoutFor`: 0 unless
`row.transient`, critical never). The shell did what was decided; the
check still tested the behaviour before it. Nothing in the PR checks
tied the guest to `timeoutFor`, so the drift showed only in the ISO E2E
on main, among other failures, and stayed.

## Decision

The guest checks what ADR 0335 decided, each through the path a real
sender takes:

1. A plain card (`notify-send --print-id -t 6000`) rises and the centre
   keeps it, as before.
2. It is still up 8 s later, past the 6 s its sender asked for: a plain
   card stays until it is closed.
3. Its sender closes it (`org.freedesktop.Notifications.CloseNotification`
   with the id notify-send printed, over the session bus with gdbus): the
   card goes (`closedBySender`) and the centre keeps the words. This
   also leaves the corner empty for the muted and do-not-disturb checks
   that follow, which look for no card at all.
4. A transient card (`notify-send --transient -t 3000`) rises and goes
   by itself within 15 s.

`tests/panels_e2e_test.sh` (Shell job, every PR) now ties the guest to
the shell: `timeoutFor` keeps its "0 unless transient" line, the service
connects the sender's close, the guest sends a transient card for the
time check, checks the plain card stays, closes it with
CloseNotification, and no longer waits for a plain card to time out.
A change to either side fails on the pull request, not on main.

The timing is also run, not only read (Greptile on #419): the same test
runs `panel_notifications_a` against stand-ins, a virtual clock that
`sleep` and `wait_until` move and a card daemon of one of three kinds.
ADR 0335's daemon passes every check; a daemon that times out a plain
card fails the "stays" check, and one that never lets a transient card
go fails the "goes" check. Dropping the guest's 8 s wait or its wait
for the transient card to go makes one of these fail.

## Consequences

- The notifications panel's E2E checks what ships, and the transient
  path (which had no check on the installed system) is now covered, as
  is the sender's close.
- The check takes about 10 s longer (the 8 s stay and the transient's
  3 s).
- Not checked here: the ISO E2E itself runs on main (or a PR with the
  full-ci label); this sandbox runs no VM.
