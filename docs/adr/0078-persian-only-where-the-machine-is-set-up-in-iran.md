# 0078. Persian only where the machine is set up in Iran; Alt+Shift only with two layouts

- Status: accepted (2026-12-10, Saman)
- Date: 2026-12-10
- Amends: [0030](0030-latin-first-keyboard.md) decision 1 (Persian after
  every choice)

## Context

ADR 0030 made the installer write the keyboard chosen at install into
`/etc/simurvan/keyboard.lua` with Persian always after it: `de` gave
`de,ir`, `ru` gave `us,ru,ir`, `us` gave `us,ir`. The desktop's and the
login screen's defaults (`hypr/input.lua`, `greeter/hyprland.lua`) were
`us,ir` with Alt+Shift (`grp:alt_shift_toggle`) switching between them.

Saman, 2026-12-10: someone installing Simurvan outside Iran should not
get a Persian layout they never asked for. Alt+Shift then switches to a
layout they cannot read, by accident, in the middle of a password or a
shortcut; and with a single layout the toggle only turns Alt+Shift into
a group switch that goes nowhere.

The installer asks for a time zone (`TIMEZONE`, `Answers::timezone`)
before it writes the keyboard: the one answer that says where the machine
is set up.

## Decision

1. **Persian follows the chosen keyboard only in Tehran's time zone.**
   `regions::keyboard_lua(xkb, timezone)` appends `ir` only when the time
   zone chosen in the installer is exactly `Asia/Tehran`
   (`regions::PERSIAN_ZONE`); in any other zone the file holds only the
   chosen layout. ADR 0030's rule is unchanged: a layout that does not
   type Latin still comes after US English (`ru` gives `us,ru` outside
   Tehran, `us,ru,ir` in it), and Persian chosen as the keyboard is
   `us,ir` anywhere.
2. **Alt+Shift only with two layouts or more.** The installer writes
   `kb_options` with the layouts: `grp:alt_shift_toggle` when there are
   two or more, `""` when there is one.
3. **Defaults are US English alone.** With no installer answer (the
   defaults before `keyboard.lua` is read: `hypr/input.lua` and
   `greeter/hyprland.lua`) the layout is `us` and there is no toggle.
4. **A machine installed before keeps its switch.** Its `keyboard.lua`
   names two layouts (`us,ir`, `de,ir`) and no options: it relied on the
   default's toggle, which is gone. `hypr/layers.lua` reads that file as
   text after loading it and, when it names two layouts or more and no
   `kb_options`, sets the toggle (`M.keyboard_switch`). Nothing rewrites
   the machine's own file (ADR 0028). A user who wants Persian elsewhere
   adds it in `~/.config/simurvan/input.lua` (the user layer wins).

## Consequences

- An install in UTC, Berlin or New York with a German keyboard types
  German only, on the console, the boot screen, the login screen and the
  desktop; Alt+Shift reaches applications as Alt+Shift.
- An install in Tehran's time zone is as before (`de,ir`, `us,ru,ir`,
  Alt+Shift).
- The ISO E2E install job (UTC, German) now expects `de` alone and no
  toggle; the dual-boot job (Asia/Tehran, Russian) still expects
  `us,ru,ir`, now with the toggle written in the file.

## Test

- `simurvan-install-core` unit tests: `regions::tests`
  (`keyboard_lua_keeps_persian_second_in_tehran`,
  `outside_tehran_only_the_chosen_keyboard_and_no_toggle`,
  `a_layout_that_is_not_latin_comes_after_us_english` in both zones,
  every line of systemd's `kbd-model-map` in both zones); `steps`
  install tests (UTC gives `de` and `us` alone,
  `persian_follows_the_keyboard_only_in_tehrans_time_zone`).
- `tests/hypr_lua_check.py`: the desktop and the login screen with an
  older two-layout `keyboard.lua` keep Alt+Shift, a new one-layout file
  and no file at all have none, no file is `us`.
- ISO E2E: `iso-guest.sh` (UTC, `de`: the file, and `hyprctl getoption
  input:kb_layout` without Persian), `dual-guest.sh` (Asia/Tehran, `ru`:
  `us,ru,ir` and the toggle).
