# ADR 0225: Notifications say what matters, mute an app

- Status: proposed (2026-12-17)
- Builds on: ADR 0194 (notifications in the shell), ADR 0207 (notifications, calm and whole)
- Changes: ADR 0207 (the line under the count; do not disturb as a switch), ADR 0208 (the app's header had no mark and no count)

## Context

The centre (ADR 0207) opened on how many notifications were new and, under
it, "5 notifications from 4 apps": a count of counts that says nothing a
person can act on. A critical notification (a battery about to die) sat
wherever its time put it. Do not disturb was a switch with no end, so a
person who wanted an hour of quiet had to remember to turn it off. Each app
was named in words only, a notification's picture (a person, an album) was
shown only on its corner card, and an app that sent too much could only be
silenced by closing its notifications one at a time. Saman chose each
change below on 2026-12-17.

## Decision

1. The answer first: "N new" stays large; the line under it names the most
   important notification in words: the newest unread critical one, else
   the newest unread one from an app that is not muted, as its summary and
   the start of its body when short ("Battery low, 12% left"). Why cards
   wait (do not disturb, quiet hours, an app on full screen) still takes
   that line while it holds; with nothing unread it keeps the count of
   apps. A critical headline is said in the theme's danger colour.
2. Critical notifications always come first in the list: first in their
   app's group, and that group before the others; otherwise the order is
   kept (`Notify.groups`, `Notify.criticalFirst`).
3. Do not disturb is one row with chips: Off, 1 hour, Until morning (the
   next 07:00, or the end of quiet hours when they are on) and On (until
   turned off). The row says "Off", "On" or when it ends ("Until 18:05").
   Left and Right move between the chips, Enter or a click picks one. The
   chips are fills only: the one in use takes the accent, the keyboard's a
   soft accent; no edge.
4. The end lives in the Notifications service, not the page: it is kept in
   `notifications.json` with the history, one single-shot Timer waits for
   it (re-armed in steps of at most a day) and turns `Status.dnd` off with
   `Status.setDnd(false)`. Nothing polls. Turning do not disturb off
   anywhere else (the bar, the menu, `simurvan dnd off`) forgets a pending
   end; a change the shell itself made in the last 5 s is not taken for the
   person's, since the status stream may still report the old value. An
   end that passed while the machine slept ends when the centre opens or
   the next notification comes.
5. Each app's header shows its icon at 22 px (from the notification's icon
   or desktop entry; a line icon, stroke 2, when it has none), its name,
   how many, and a small bell to mute or unmute it.
6. A notification that carries a picture shows it at 48 px, rounded with
   the theme's control radius, at the right of its row. Only a `file://`
   path, an absolute path, or the `image://` source Quickshell gives is
   drawn (`Notify.safeImage`); a network address is never fetched.
7. Mute an app: M on a chosen notification, or the bell on its header,
   mutes its app. Its new notifications no longer show as corner cards and
   go straight to the centre, unread and counted; a critical one still
   shows. A muted app's header says "Muted", and M or the bell unmutes it.
   Muted apps are kept in `notifications.json`. The summary says "Muted
   Chat" or "Unmuted Chat"; the keys at the foot name M.

## Consequences

- Muting is by the app's name as it sends it; two apps that send the same
  name are muted together.
- The ADR 0207 check that counted two ToggleRows now accepts the do not
  disturb chip row; the ADR 0208 check in `tests/shell_hci_test.sh` that
  wanted no mark on the app's header now wants its icon and count.
- The timer is a Qt timer: after a long sleep it may fire late, which is
  why the centre and each new notification check the end too.
- Not verified with real senders (pictures from real apps, critical ones
  from a real battery) or real hardware; the previews are rendered
  separately.

## Tests

`tests/shell_notifications_test.sh` gains 38 ADR 0225 checks (125 in all;
the 38 fail on the commit before): the headline in words and its order,
critical first in the list, the end of "1 hour" and "Until morning" (with
and without quiet hours), the row's words, the lit chip, muted cards held
but critical ones shown, mute and unmute, safe pictures, and the page and
service wiring.
