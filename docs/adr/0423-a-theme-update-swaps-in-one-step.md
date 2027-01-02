# 0423. A theme update swaps the theme in one step

- Status: proposed
- Date: 2027-01-02
- Amends: ADR 0420 decision 2 (an unchanged imported theme is swapped, the
  old kept aside until the new is in place)

## Context

`simurvan theme install <name>` over an imported theme, and `simurvan
theme update`, put the new copy in place by two renames: the old folder
moved aside, then the staged one moved to its name. Between the two, the
theme's folder does not exist. The themes watcher (ADR 0418) follows one's
own themes folder with inotify and no polling, so it can see that moment,
list the theme as missing and drop it from the Themes room, then add it
back an instant later. A person wearing the theme can see it flicker out
of the room during an update.

The same two renames also let a change slip: the old copy was checked
before the renames and deleted after them, so a file the person saved in
between went with it (review on #517).

## Decision

- An imported theme already in place is exchanged with the staged copy in
  one step, `renameat2(RENAME_EXCHANGE)` through rustix's safe
  `renameat_with` (no `unsafe`): at every moment the theme's folder exists
  and is either the whole old copy or the whole new one. The old copy ends
  up in the staging folder.
- The old copy is then checked again, as the import wrote it (every file
  its sum, no other file). If it changed since the first check, the two are
  exchanged back: the person's copy is in place again, untouched, the new
  one is dropped, and the install says so. Only an unchanged old copy is
  deleted.
- A theme new to one's themes is moved in with `RENAME_NOREPLACE`, so a
  folder made under that name meanwhile is never replaced.
- One install publishes at a time: an exclusive lock on one's themes
  folder (`File::lock`) is held while checking and swapping.
- Where the file system or kernel has no exchange or no-replace flag
  (`EINVAL`, `ENOSYS`, `ENOTSUP`), the swap falls back to renames through a
  hidden name (the old behaviour), and a new theme to a plain rename after
  checking the name is free; correctness holds, only the one-step
  guarantee is lost there.

## Consequences

- The watcher never sees an imported theme missing during an update on
  the file systems Simurvan installs (ext4, btrfs, xfs, tmpfs all have
  `RENAME_EXCHANGE`).
- A change saved during an update is never lost.
- Tested in `theme_import_tests.rs`: `an_update_swaps_the_theme_in_one_step`
  (the theme exists after every step of the swap; failed with the two
  renames) and `a_change_made_during_the_swap_is_kept`. The fallback
  paths are exercised with the one-step rename given as refused
  (`swap_by`, `place_by`): `without_the_exchange_flag_the_swap_still_swaps`
  and `without_the_no_replace_flag_a_folder_there_is_kept`.
