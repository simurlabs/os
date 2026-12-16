# 0194. Notifications in the shell

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Item 2 of the completeness list Saman approved on 2026-12-16.

## Context

mako drew every notification: a box in a corner with no centre, no
history, no way to see what came while away, and do not disturb lived in
mako's mode (`makoctl`), so it was unknown whenever mako was not running.
Nothing offered a verification code to copy, an app's buttons were not
reachable by keyboard, and a full-screen app or a meeting at night got
the same cards as any other moment.

## Decision

1. The shell serves `org.freedesktop.Notifications` itself
   (`shell/services/Notifications.qml`, Quickshell's NotificationServer:
   actions, markup, links, images, persistence and inline replies on).
   The desktop no longer starts mako. mako stays installed as the
   fallback: D-Bus starts it when a notification comes while the shell is
   not running. When the shell starts it takes the service over only once
   mako shows nothing (`makoctl list`), so a notice on the screen is never
   lost; until then it asks again every 20 s.
2. What a card may draw is decided in one place, `shell/services/Notify.js`
   (pure functions, tested with node): the body is escaped whole, then only
   `<b>`, `<i>`, `<u>`, `<br>` and `<a href>` to a plain http(s) link with
   no user name, quote or control character are put back, drawn as Qt's
   StyledText. Entities are decoded at most three times. Anything else is
   shown as the text it is.
3. Cards (`bar/Toasts.qml`): on the screen in use, in the corner on the
   bar's side (ADR 0191), newest nearest the bar, three at most and a line
   for the rest. Square, 380 px, the app's picture or icon (else its
   letter), its name and when, the summary, four lines of body, the
   sender's buttons (three at most) and its reply field. A 2 px edge says
   the urgency (saffron, red for critical, quiet for low); a line on the
   bar's side runs out with the card's time and stops while hovered or
   typing. Time: critical stays; a sender's own timeout is kept between 2
   and 30 s; otherwise 5 s plus 50 ms per character past 60, at most 12 s.
   Click: the sender's default action; right click: close.
4. Codes: a "Copy 482913" button only when a word that says so ("code",
   "verification code", "PIN", "OTP", "passcode"...) sits within 40
   characters of something shaped like a code (4 to 8 digits, two groups
   of three, or 6 to 8 capital letters and digits mixed). A year, an order
   number with no such word, and names ending in a capital "Code" are
   never offered. At most two per notification.
5. When cards wait: do not disturb, quiet hours (a daily window, crossing
   midnight allowed, off by default 22:00 to 07:00) and an app filling the
   screen in use hold cards; a critical card always shows. Held cards go
   to the centre, unread.
6. The same summary and body from the same app within 3 s is one card (a
   web app open in two tabs).
7. The centre: a panel (`notifications`, SUPER+CTRL+I, the bar's bell, the
   menu, `qs ipc call shell notifications`). Do not disturb and quiet
   hours on top; every notification grouped by app, newest first, three
   per app until "Show more"; unread marked with a saffron edge; Enter
   runs a notification's own action, Delete closes it, Clear all. Opening
   it takes the cards off the corner; closing it marks all read.
8. The bar's bell (letter I in bar mode) shows only while something is
   unread, with the count (9+ past nine); unfolded (SUPER+X) it is always
   there.
9. Do not disturb is one switch for the bar, the menu, the centre, the
   shell and mako: `simurvan dnd on|off` writes it to
   `~/.local/state/simurvan/dnd` and tells mako when it runs; mako not
   running is no longer an error.
10. Kept across a restart in `~/.local/state/simurvan/notifications.json`:
    the quiet hours and the last 100 notifications, never a transient one
    and never one that carried a code; no actions or pictures are kept.

## Consequences

- A notice that comes while the shell restarts is still shown (mako), and
  the shell does not take over while mako shows it. The ISO E2E check of
  shell-watch's notice accepts either mako's list or the shell's history.
- The history is on the disk in the user's state directory, like the menu's.
  Codes never are.
- mako's own config and theme files stay for the fallback.
- Not verified on a real session yet: real senders (a browser, a chat app),
  inline replies, the full-screen hold. The cards and the centre were
  rendered headless with sample notifications.
