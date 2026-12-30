# ADR 0380: A theme apply is one at a time, every file is written one way, and Hyprland is told

- Status: proposed
- Date: 2026-12-30
- Builds on: ADR 0080 (`theme apply` and its record), ADR 0148 (links that are followed), ADR 0195 (the Appearance page), ADR 0235 (Neovim told)
- Changes: `crates/simurvan-cli/src/theme_apply.rs`, `crates/simurvan-cli/src/main.rs`, `crates/simurvan-cli/src/{appearance_panel,apps_live,defaults,font_panel,keyboard_panel,layouts,monitor_panel,pointer_panel,system_panel}.rs`, `docs/CLI.md`

## Context

The themes review (audit TH-3, TH-4, TH-7) found three gaps at the edges
of `theme apply`:

- **Two applies at once mix two themes.** Each file is written whole, but
  nothing kept a second apply out while the first was writing. Settings
  and By hour at the same minute could leave the terminals in one theme
  and the rest in another; the record, written last, then said every
  file was the newer theme, so the mixed file was never read again.
- **Four weaker copies of the atomic write.** The keyboard, monitor, font
  and defaults panels (and through them Appearance, the pointer and the
  layouts) each had their own: a fixed `<name>.tmp` beside the file, no
  fsync, and a dotfile manager's link replaced by a plain file. Only one
  of them followed links.
- **Hyprland was not told.** The border colour and rounding reached the
  running desktop only if Hyprland's watcher noticed the theme file,
  which is pulled in with `require`, not the main config.

## Decision

1. **One apply at a time.** Every apply (`theme apply`, an Appearance
   change, By hour's minute, `theme set`, `theme remove`) holds an
   `flock` on `$XDG_STATE_HOME/simurvan/theme-apply.lock` for all it
   writes: the files, the record, GSettings, the greeter's accent and the
   running programs it tells. One that finds it held waits, up to thirty
   seconds, then fails without writing anything. The kernel lets go when
   the process ends, so the login's `timeout` cannot leave it held.
2. **The newest request wins.** An Appearance change, `theme set` and By
   hour's minute take the lock before they read or keep the page's
   choice (`appearance.json`, the page's block of `look.lua`, the gaps
   and Glass told to Hyprland) and hold it through the apply. One that
   cannot hold it changes nothing; one that waited reads the choice the
   apply before it kept, so the newest request is the one worn. An
   explicit `--theme` is applied as asked.
3. **One atomic write.** Every panel writes through `write_text`, the
   text form of the write `theme apply` already used: a hidden temp name
   of its own beside the file (`O_EXCL`), the file and the directory
   synced, the old file's mode kept, and a link written through to its
   target, so the link stays (ADR 0148's rule for links in shared
   directories still holds). The four copies are gone.
4. **Hyprland is told.** When an apply writes Hyprland's theme file, the
   running Hyprland reads its config again (`hyprctl reload`, as the
   shell's restart and the lid do), so the theme's file and then the
   person's `user.lua` are read in the order a start reads them, and the
   person's own settings still win. An `eval` of the theme's text alone
   would come after `user.lua` and override it. With no Hyprland (no
   `HYPRLAND_INSTANCE_SIGNATURE`: a TTY, a test, before the desktop),
   while an update holds it paused (`simurvan-paused`) or after an update
   replaced its binary (`simurvan-desktop-stale`), it is not tried: the
   update's own reload, or the restart, reads the file. A Hyprland that
   does not answer is not an error. A screen change being tried
   (`monitors` trial, until it is kept or put back) lives only in the
   running Hyprland, so a reload would drop it: the reload runs under the
   trial's lock, and the trial's rules are put back on top right after.

## Consequences

- The files and the record are always one theme's; the record can no
  longer pin a file from another apply.
- A dotfile repo's `look.lua`, `input.lua` or `monitors.lua` stays a link
  after a change in Settings; a file named `<name>.tmp` beside one is no
  longer touched.
- Border colour and rounding change at once on a theme switch. A reload
  also drops what `hyprctl eval` alone had set; every such setting the
  system makes is kept in a file the config reads (look.lua, monitors.lua,
  the layouts), so it comes back with the reload, and a screen change
  still being tried is put back on top.
- An apply that is stuck for thirty seconds makes the next one fail
  with a message. Every step an apply waits on is bounded, and the wait
  is longer than all of them together (checked when it is built):
  GSettings' calls share one 5 s deadline (`timeout`; a limit for each
  call alone let a dconf that hangs hold the lock for 15 s and more),
  the switch back from the plain GTK 3 theme 5 s of its own, so GTK 3
  apps are never left in the plain theme,
  Hyprland's reload and a trial put back on top 5 s each, each stopped
  at most 2 s later. A Neovim that does not answer adds its 2 s.
- Tests: `a_second_apply_cannot_write_while_the_first_is_writing`,
  `an_apply_that_waits_writes_once_the_first_is_done` and
  `an_apply_that_cannot_hold_the_lock_fails` (`theme_apply.rs`);
  `a_program_that_hangs_is_stopped` and
  `gsettings_calls_share_one_deadline` and
  `the_switch_back_runs_after_the_deadline` (`apps_live.rs`);
  `a_reload_puts_the_trial_back_on_top` (`monitor_panel.rs`);
  `theme_apply_keeps_a_screen_change_being_tried` (`tests/cli.rs`);
  `an_appearance_change_that_cannot_hold_the_lock_changes_nothing`
  (`tests/cli.rs`);
  `write_text_writes_through_a_dotfile_link` and
  `write_text_never_uses_a_fixed_temp_name` (`main.rs`); the CLI tests
  `theme_apply_tells_a_running_hyprland` and
  `theme_apply_without_hyprland_is_quiet`. Hyprland's own reaction to the
  reload is not tested here: it needs a running desktop.
- Rolling back is reverting this change; the lock file left in the state
  directory is harmless and can be removed.
