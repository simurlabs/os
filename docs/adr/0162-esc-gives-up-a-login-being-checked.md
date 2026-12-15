# 0162. Esc gives up a login being checked

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 3 (the login screen's keys): Esc also gives up a login while greetd checks it
- Fixes audit RX-UI-7 (its second part; the first, a 90 s limit on a login greetd never answers, needed no decision). Does not edit 0072.

## Context

From Return on, the login screen's field is the progress line (ADR 0074)
and takes no keys while greetd checks the password (`open` is false). A
login that waits on PAM (a directory server offline, a device that never
comes, a fingerprint reader asking for a finger) could only end when
greetd answered, after the 90 s silence limit, or with `Ctrl+Alt+F2`.
ADR 0072 decision 3 gives Esc one job: emptying the field.

## Decision

1. **Esc while a password is being checked gives that login up.** The
   field (`Hairline.qml`) hears Esc while the phase is `auth` (its input
   takes no keys then) and sends `cancel`; `Greeter.qml`'s `giveUp()`
   cancels the session at greetd (`Greetd.cancelSession()`) and the
   screen is back where it was before Return: the field open, empty and
   with the keyboard.
2. **Not a failure.** Nothing was refused: no ember line, no shiver, no
   words, and no count of failures. A later answer from greetd for that
   login is ignored (the phase is `idle`, as for the 90 s limit).
3. **Never once accepted.** In `launching` (greetd accepted the password
   and starts the session) Esc does nothing, as the 90 s limit does.
4. **Otherwise as before.** With nothing being checked Esc empties the
   field (decision 3 unchanged). No other key is added.

## Consequences

- A person who pressed Return by mistake, or whose login hangs, gets the
  field back at once instead of waiting or switching to a text console.
- `docs/KEYBINDINGS.md` says so.

## Test

- `tests/greeter_keys_test.sh` (real key presses, qmltestrunner on the
  offscreen platform): with the field closed in `auth`, Esc sends
  `cancel` once; back in `idle` the field has the keyboard and types; Esc
  then only empties it; in `launching` Esc gives nothing up.
- `tests/shell_logic_test.sh`: `giveUp()` cancels at greetd only in
  `auth`, clears the words and is no failure (no `fail`, `rejected` or
  count) and leaves the screen as before Return (phase, conversation,
  steps and line emptied); the field's `cancel` calls it.
