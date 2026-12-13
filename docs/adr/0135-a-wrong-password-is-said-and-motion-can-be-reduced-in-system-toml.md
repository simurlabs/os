# 0135. A wrong password is said in words, every control has a name, and reduced motion is a system.toml key

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 4 (a wrong password now has words) and decision 8 (what turns motion off)
- Builds on: [0014](0014-graphical-login.md), [0096](0096-root-reads-only-the-machines-system-toml.md). Does not edit them.
- Fixes audit UI-6.

## Context

A rejected password was shown only by colour and motion: the hairline
turned from saffron to ember and the bird shivered (ADR 0072 decision 4,
"no words"). With motion reduced the shiver is off, so a one-pixel line
changing colour was the whole message. People with colour-vision
deficiency or low vision could not tell a wrong password from "still
checking" (WCAG 1.4.1, use of colour).

No item in the shell had an accessible role or name: a screen reader met
the password field, the panels' switches, sliders and buttons, and the
island's segments as unnamed shapes.

Reduced motion was read only from `SIMURVAN_REDUCED_MOTION=1`, which
nothing set; there was no setting for it.

## Decision

1. **A wrong password is said.** The words under the line, in parchment,
   are "Wrong password" (or what PAM said, as before). The ember line and
   the shiver stay; they are no longer the only cue.
   `Zafaran.failureWords` returns the words it is given, trimmed.
2. **Every control has a role and a name.** The login field is an
   editable text, a password edit while hidden, named "Password for
   <person>" or "Username", its description the words under the line (Qt
   gives no name for a password edit; its role and state say
   "password"). In the shell, `Button` (its words, or `label`), `Toggle`
   (`label`, a check box), `Tile` (its title, a check box, its subtitle
   as description), `Segmented` (`label`, each option a radio button),
   `SliderRow` (`label`, a slider, its value as description), `ListRow`
   (its title), `Field` (its placeholder), `PageHeader` (a Back button
   and a heading) and `Pill` (`label`) set `Accessible.*`, and their
   press, toggle and step actions do what a click or a key does. Every
   use of a control with no words of its own gives a `label`.
3. **`appearance.reduced_motion` in system.toml** (bool, default
   `false`) turns motion off. `bin/session` reads it from the person's
   own file (`simurvan config get appearance.reduced_motion`) and
   exports `SIMURVAN_REDUCED_MOTION=1` before Hyprland starts: the
   shell's `Theme.motion` is 0, and the desktop's `look` section turns
   Hyprland's animations off. The login screen runs before anyone logs
   in and reads no one's home, so `bin/greeter` reads the machine's
   root-owned `/etc/simurvan/system.toml` (none is made, as in ADR 0096)
   and exports the same variable to the login screen. A file that is not
   valid, or no answer within 2 s, leaves the motion on and never stops
   a login. A variable already set to 1 is kept.
4. **`simurvan config get KEY [--file F]`** prints one key's value as a
   script reads it: a string as it is, a number, `true` or `false`, a
   list or table as JSON, an unset key as an empty line. No file gives
   the defaults; a file that is not valid gives no value and exits 1; a
   key system.toml does not have exits 2. Without `--file` it reads the
   caller's file, as `config path` and `config check` do.

## Consequences

- A wrong password reads the same with motion reduced and in grey.
  ADR 0072's "no words" no longer holds for a wrong password.
- A screen reader can name the login field and every control of the
  island and the panels; the Wi-Fi panel's scan button is named too.
- Reduced motion has a setting, applied at the next login (the desktop)
  or the next start of the login screen. The login screen follows the
  machine's file, not a person's: who wants it there sets it in
  `/etc/simurvan/system.toml` as root.
- `Handoff.coverArt` changes, as `Zafaran.js` is part of what the
  cover's picture is drawn from (ADR 0079); the picture's pixels do not.
- Tests: `tests/shell_logic_test.sh` (the words, every control's role
  and name, every label given), `tests/greeter_keys_test.sh` (the
  field's role, name, password state and description under
  qmltestrunner), `tests/greeter_test.sh` (the login screen reads the
  machine's file), `tests/theme_login_test.sh` (the session exports it
  from the person's file), `tests/hypr_lua_check.py` (no window
  animations with it), `config_get_prints_one_value_or_its_default`
  and `reduced_motion_is_off_unless_asked_for`.
