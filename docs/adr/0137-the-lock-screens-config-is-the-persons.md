# 0137. The lock screen's config is the person's; the theme reaches it through an include

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-13
- Audit fix RC-20 (low). Amends [0080](0080-the-theme-is-applied-again-at-each-login.md) decision 4 and [0064](0064-appearance-theme-is-the-theme.md) for the lock screen only.

## Context

Five of the six files `simurvan theme apply` writes are includes the
person's own file pulls in (`hypr/simurvan-theme.lua`,
`foot/simurvan-theme.ini`, `fuzzel/simurvan-theme.ini`,
`mako/simurvan-theme`, `simurvan/theme.json`). The sixth was
`hypr/hyprlock.conf`, hyprlock's only config file: the whole lock screen,
layout and colours. By ADR 0080 decision 4 an edited copy was replaced at
every theme change and kept aside, so a lock screen of one's own could
not survive a theme change. A backup was kept as one `.bak`, which the
next change overwrote (fixed with RC-4: `.bak`, `.bak.1`, … and a backup
is never replaced).

hyprlock reads `source = FILE` (`CConfigManager::handleSource`; a relative
path is taken from the config file's own directory, so it holds with a
moved `XDG_CONFIG_HOME`) and hyprlang `$variables`.

## Decision

1. **The generated lock screen file is variables only**:
   `hypr/simurvan-hyprlock-theme.conf` defines `$simurvan_base`,
   `$simurvan_surface`, `$simurvan_border`, `$simurvan_text`,
   `$simurvan_muted`, `$simurvan_accent`, `$simurvan_danger`,
   `$simurvan_warning` and `$simurvan_radius` from the theme, and no
   section. It is one of the six generated files, with ADR 0080's record,
   `.bak` and `--force` rules.
2. **`hypr/hyprlock.conf` is the person's.** The skel file
   (`/usr/share/simurvan/skel/hypr/hyprlock.conf`) begins with
   `source = simurvan-hyprlock-theme.conf` and holds today's layout in
   those names. `simurvan theme apply` places it when there is none, and
   never writes it again: not at a theme change, not with `--force`.
3. **Once, for a home from before**: a `hyprlock.conf` that is exactly
   the whole file an earlier simurvan wrote (its SHA-256 is the record's
   old `hyprlock` line) is replaced by the skel file, with no backup (it
   was simurvan's text). One the person changed, or one with no record to
   compare, is left as it is: it keeps working, no longer follows the
   theme, and the run that first records the new file says so once, with
   the line to add. A link, a directory or a file without simurvan's
   header is never touched.
4. The new file is recorded as `hyprlock-theme`; the old `hyprlock`
   record line goes after that run.

## Consequences

- A changed lock screen survives every theme change and update; a theme
  change still restyles it through the variables.
- `simurvan theme render hyprlock` prints the variables, not a whole
  config.
- Tests: `the_lock_screen_render_is_the_variables_the_skel_file_uses`
  (theme), `the_lock_screen_config_is_placed_once_and_never_written_again`,
  `an_earlier_whole_lock_screen_file_simurvan_wrote_is_replaced_once`,
  `a_changed_earlier_lock_screen_file_is_left_and_said_once`,
  `a_persons_own_lock_screen_config_or_link_is_never_touched` (CLI),
  `tests/theme_login_test.sh` (a line the person added to `hyprlock.conf`
  is there after two theme changes).
- Not proved in a session: hyprlock 0.9.7 drawing the skel file (the
  layout is the earlier file's, line for line, with variables for the
  colours).
