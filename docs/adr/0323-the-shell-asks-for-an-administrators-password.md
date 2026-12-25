# ADR 0323: The shell asks for an administrator's password

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0250 (the lock screen's card and field), ADR 0318 (a drive's card asks for its passphrase), ADR 0076 (what the desktop starts)
- Changes files: `shell/bar/PolkitAsk.qml`, `shell/services/PolkitAsk.js`, `shell/shell.qml`, `shell/components/Icons.js` (`user`), `system/usr/share/simurvan/hypr/autostart.lua`, `system/usr/share/simurvan/bin/login-prewarm`; tests `tests/shell_logic_test.sh`, `tests/hypr_lua_check.py`

## Context

When a program needs a right it does not have (an update through
`pkexec`, a service, a disk), polkit asks the session's agent to ask the
person for an administrator's password. That agent was hyprpolkitagent: a
window of its own, in its own look, saying polkit's sentence as it comes
("Authentication is required to update the system."). It is the one
password dialog a person sees every day, and it looked like no other part
of the desktop. Saman chose it (2026-12-25 16:38) as the first part of the
alpha 3 lock and security item, approved the render at 16:41 and asked
(16:42) for a person's mark beside their name instead of a letter, then
(16:54) for the person glyph rather than a picture.

Quickshell, already the shell, has a polkit agent service
(`Quickshell.Services.Polkit`), built in Simurvan's package (`polkit` is a
dependency, the service on by default).

## Decision

1. **The shell is the session's polkit agent.** `shell.qml` holds a
   `PolkitAgent`; its request (`flow`) is shown by `PolkitAsk` on every
   screen, drawn only on the screen in use.
2. **Never no one to ask.** hyprpolkitagent (still installed) asks in the
   shell's place whenever the shell cannot:
   - If, 5 s after the shell starts, it is not the registered agent
     (another agent holds the session, or polkit refused it), the shell
     starts hyprpolkitagent.
   - The shell's watchdog, outside the shell (`bin/shell-watch`, ADR 0036,
     0161; Greptile on #380): when the shell stops, it starts
     hyprpolkitagent, and stops it just before it starts the shell again,
     so the shell is the agent again; when it gives the shell up, or the
     shell never drew, hyprpolkitagent is left running for the session.
     A shell started from elsewhere during the watchdog's back-off may
     have tried to be the agent while hyprpolkitagent was: the watchdog
     stops hyprpolkitagent and asks that shell, by IPC (`polkitBack`), to
     make its agent afresh (Graphite on #380).
   - A shell that runs but draws nothing (ADR 0036) would hold the agent
     and ask on a card no one sees: the watchdog first tells it, by IPC
     (`polkitAway`), to give up being the agent (the agent is made in a
     `Loader` the shell turns off), then starts hyprpolkitagent
     (Greptile on #380).
   The desktop no longer starts hyprpolkitagent itself, and the login
   prewarm no longer reads it.
3. **The card.** The screen in use dims; one card in its middle, the
   drive card's family (ADR 0318):
   - "Allow a change", then what will be done: polkit's message as the
     thing done (`PolkitAsk.what`: "Authentication is required to update
     the system." reads "Update the system"; any other message is kept,
     trimmed), and under it, small and quiet, the exact action asked for
     (`org.freedesktop.policykit.exec`), so what is allowed is never
     vaguer than what polkit was asked. It is in the shell's own face: no
     monospace in the bar's popups (ADR 0247).
   - Who answers: the person glyph in a soft accent circle beside their
     name (the name they go by, else the account). Saman (16:54) chose the
     glyph over the account's picture and over a letter.
   - The password field of the lock screen (ADR 0250): what is typed
     draws one accent line from the middle, and the keyboard layout sits
     in the field, since a password typed in the wrong layout is the
     commonest wrong password. Ctrl+H shows it.
   - A wrong password: "That password did not work. Try again." in the
     danger colour under the field, which empties. Anything else PAM says
     (a fingerprint reader asking for a finger) is shown there too.
   - Enter or Allow submits; Esc or Cancel cancels the request. The field
     empties on each; the password goes to polkit and is kept nowhere.
4. **The keyboard is the card's only while it asks**
   (`WlrKeyboardFocus.Exclusive`, else `None`): a password is never typed
   into the window behind it. The field has it whenever a password is
   asked for: when a request opens, after a wrong password, and when PAM
   asks again (Greptile on #380).
5. **Nothing of one request reaches the next** (Greptile on #380): a
   request that begins, ends, or is taken back by the program or polkit
   empties the field and hides it again (Ctrl+H does not carry over).

## Consequences

- One look and one way to type a password across the lock screen, a
  locked drive and an administrator's password.
- If the shell stops while a request waits, polkit cancels the request
  and the program says so; a request while it is down is asked by
  hyprpolkitagent, and one asked by hyprpolkitagent when the shell starts
  again is cancelled with it.
- Tests: `PolkitAsk.js` in `tests/shell_logic_test.sh` (the message as
  the thing done, other messages kept, who, the wrong-password line) and
  source checks (the agent and its card, the fallback and no start of
  hyprpolkitagent in the desktop, the keyboard only while asking and the
  field's focus, Enter, Esc and the emptied field, a fresh field for each
  request, `polkitAway` and `polkitBack`, the glyph and never a picture or letter);
  `tests/client_env_test.sh` (the watchdog: no other agent while the
  shell is up; hyprpolkitagent while it is down, stopped just before it
  starts again; left running when it is given up; a shell that never
  drew told to give up being the agent first; a shell started from
  elsewhere in the back-off asked to be the agent again);
  `tests/hypr_lua_check.py` (the helpers the desktop starts).

Not checked: a real polkit request on an installed system (the sandbox
has no logind session, so the agent does not register there and the
fallback path is the one that ran); choosing among several administrators
(the first is asked); a fingerprint prompt through polkit's PAM stack.
