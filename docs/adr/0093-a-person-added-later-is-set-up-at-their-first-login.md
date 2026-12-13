# 0093. A person added after the install is set up at their first login

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-11
- Builds on: [0014](0014-graphical-login.md) (greetd starts `bin/session`), [0028](0028-one-home-for-simurvan-files.md) (`setup-user`, the user layer), [0064](0064-appearance-theme-is-the-theme.md) (setup-user renders system.toml's theme), [0080](0080-the-theme-is-applied-again-at-each-login.md) (the theme at each login)
- Fixes audit UI-1. Does not edit 0028 or 0080.

## Context

`setup-user` is the only thing that places `~/.config/hypr/hyprland.lua`,
the entry file that loads Simurvan's desktop
(`require("/usr/share/simurvan/hypr/simurvan")`), and the user layer
(ADR 0028). The installer runs it once, for the person it creates
(`crates/simurvan-install-core/src/steps.rs`, step 9:
`runuser -l USER -c /usr/share/simurvan/bin/setup-user`). Nothing else
does: not `bin/session`, not a pacman hook, not `/etc/skel`. The login
screen lists every person with a uid from 1000 to 59999, so a second
person made later (`useradd -m`) can log in, and their Hyprland starts
with no entry file: Hyprland's own config, not the desktop. No shell, no
keys, no lock, no cover (the login screen's last frame stays up until
Hyprland draws), and no watchdog, which that missing config starts.

Omarchy (basecamp/omarchy, read for comparison, nothing taken) seeds new
people through `/etc/skel` (static copies made by `useradd -m`) and runs a
per-person first-run step from its Hyprland autostart, marked done in
`~/.local/state`. Simurvan cannot use `/etc/skel` for this: the entry file
and the theme files are made for the person (system.toml's theme, ADR
0064), the system part is never copied (ADR 0028), and a step inside
Hyprland comes too late, because Hyprland reads the entry file when it
starts.

## Decision

1. `bin/session`, before the theme is applied (ADR 0080) and before
   Hyprland starts, runs `setup-user` as the person when their entry file
   (`${XDG_CONFIG_HOME:-~/.config}/hypr/hyprland.lua`) does not exist.
   It is the same `setup-user` the installer runs; it never overwrites a
   file the person has.
2. Only while that file is missing: a person set up once is not set up
   again, and a person who removes the file gets it back at their next
   login, as from the installer.
3. Bounded (20 s), said in the journal (`journalctl -t
   simurvan-setup-user`), never on the console. A failure never stops the
   login: Hyprland starts as before.
4. `SIMURVAN_SETUP_USER_CMD` names the program for tests, like the
   session's other `SIMURVAN_*_CMD`.

## Consequences

- A person added after the install gets the same desktop as the first.
- Their first login takes `setup-user`'s time once (the theme's six files,
  system.toml and the small user files: 114 to 156 ms measured on an
  empty home, debug build, aarch64 sandbox, 3 runs); every later login,
  and every login of the installer's person, is unchanged.
- Tested by `tests/client_env_test.sh` (order, once, failure, journal)
  and `tests/theme_login_test.sh` (the real `setup-user` and binary on an
  empty home: the entry file is Simurvan's, the user layer, the theme's
  files before Hyprland starts, nothing written at the next login).
- Not tested on real hardware.
