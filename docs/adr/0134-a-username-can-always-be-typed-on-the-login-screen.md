# 0134. A username can always be typed on the login screen; the people come from systemd's user database

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) (the field takes a username too, only when asked or when no one is listed)
- Builds on: [0014](0014-graphical-login.md). Does not edit 0014 or 0072.
- Fixes audit UI-5.

## Context

The login screen listed the people from `/etc/passwd` only, uid 1000 to
59999, shells not matching `(nologin|false)$`, and had no username entry.
Anyone not in that list could not log in graphically: systemd-homed's
accounts (uid 60001 to 60513), LDAP or SSSD accounts, a shell whose name
merely ends in `false`. With no one listed the field was closed, nothing
was said, and the login watch did not help: the login screen had recorded
`graphical`. Only someone who knew `Ctrl+Alt+F2` could log in.

## Decision

1. **The people come from systemd's user database.** `/etc/passwd` is read
   before the first frame, as before; once the first frame is on the
   screen, `userdbctl --output=classic --no-pager --no-legend user` (the
   accounts in `/etc/passwd`, systemd-homed's and, through NSS, LDAP's or
   SSSD's) replaces it when it names someone; the person chosen stays
   chosen. A person is a regular uid (1000 to 59999, or systemd-homed's
   60001 to 60513) with a login shell (not `nologin` or `false` as a whole
   file name). `shell/greeter/People.js` holds the rules.
2. **A username can always be typed.** When no one is listed, the field
   asks for a username ("Type your username"); `Ctrl+U` asks for one at
   any time, and again goes back to the list. The username is drawn as
   typed, where the password shows with Tab; Return gives it in and the
   field asks for its password, saying the name for a moment. A name with
   a space, control character, `:` or `/`, or over 256 characters, is
   refused ("Not a username"). Nothing typed for one is kept for the other.
3. **Nothing else changes.** A listed person is still chosen with Up and
   Down; greetd and PAM decide whether a typed name exists, and an unknown
   one fails as a wrong password does, so the screen says nothing about
   which accounts exist.

## Consequences

- systemd-homed, LDAP and SSSD accounts can log in graphically, listed or
  typed.
- `tests/shell_logic_test.sh` runs `People.js`; `tests/greeter_keys_test.sh`
  types a username into the field under qmltestrunner (shown as typed, Tab
  and Up/Down inert, Return gives it in, Ctrl+U asks, nothing carried
  across).
