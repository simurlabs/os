# ADR 0207: Notifications, calm and whole

- Status: proposed (2026-12-16)
- Builds on: ADR 0194 (notifications in the shell), ADR 0200 (how panels answer a person)

## Context

The notification centre (ADR 0194) worked, but it answered unlike the
panels made after ADR 0200: every notification was a bordered box with an
accent ring when chosen, a large "Clear all" button cleared everything on
one press, codes and actions were full buttons, the switches were small
toggles, and nothing said what had just happened. The keyboard could be
left with no row when a notification closed.

## Decision

1. The answer first: how many are new, large ("5 new", "All read",
   "Nothing new"), and under it how many from how many apps, or why cards
   are waiting here (do not disturb, quiet hours, an app on full screen).
   An empty centre says that cards land here when they leave the corner.
2. Do not disturb and quiet hours are plain rows (PanelRow): Enter, or Left
   and Right, turn them, and the row says "On" or "Off". The hours show
   under quiet hours only while it is on; Enter in a field keeps them.
3. Notifications are quiet rows with no box: the 6 px unread square before
   the title (red when critical), the time, the body (three lines at most),
   and its actions as words in the accent ("Copy 482913", "Reply"). Chosen,
   the row takes the quiet fill (Feel), never an edge or a ring.
4. Keys: Up and Down move; Enter does the notification's own action; 1 to 3
   its other actions (codes to copy first); Delete closes it; Shift+Delete
   closes the app's; C twice within 3 s clears all, the rows go red and the
   summary says "Press C again to clear all"; Esc keeps them. Left and Right
   do nothing on a notification, and the keyboard stays.
5. What just happened is said on the summary for 1.8 s ("Closed",
   "Cleared 5"), and on a switch's row ("On", "Kept").
6. When a row goes, the keyboard moves to the row now in its place, or to
   do not disturb when none is left. The keys at the foot name what the
   chosen row's keys do.

## Consequences

- The big "Clear all" button is gone; mouse users close an app's group with
  its small x, a notification with a right click or its group's x.
- The shell logic test counts each use of a Toggle that needs a label; the
  centre's two Toggles became rows, so that test counts two fewer (207 to
  205), with nothing it checked lost.
- Not verified with real senders, real inline replies or real hardware.

## Tests

`tests/shell_notifications_test.sh` gains 14 ADR 0207 checks (87 in all; the
14 fail before).
