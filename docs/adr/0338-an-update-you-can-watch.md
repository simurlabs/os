# ADR 0338: An update you can watch

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0210 (the Updates panel), ADR 0019 (download before the snapshot), ADR 0161 (the shell kept up), ADR 0218 (the System panel's restarts)
- Changes: `crates/simurvan-system/src/progress.rs` (new), `crates/simurvan-system/src/update.rs` (`checkup_db`, `sizes`, `caches`, `watch_download`, the steps said), `crates/simurvan-cli/src/sys_cmds.rs` (`pending_json` with sizes, `report_unprotected`, the last line), `crates/simurvan-cli/src/main.rs` (`update --progress`, `restart`), `crates/simurvan-cli/src/system_panel.rs` (the shell restart reads Hyprland's config first), `system/usr/share/libalpm/hooks/92-simurvan-desktop-reload.hook` and `system/usr/share/simurvan/bin/desktop-reload` (new), `shell/services/UpdateLogic.js` (new), `shell/services/Updates.qml`, `shell/panels/pages/UpdatesPage.qml`, `docs/CLI.md`, tests

## Context

The Updates panel said how many updates wait and showed the last line
pacman printed while it ran: a line of pacman's own words, often a
download bar cut to its last frame, or nothing for a minute. Nobody could
tell what was downloading, how much was left, or what was being
installed. It never said how big an update was before it began.

After the update it guessed a restart from those words: any line with
"reboot" or "restart" in it asked for one, so a package's message asked
for a restart nothing needed, and a new graphics driver that did need one
went unsaid.

And Hyprland reloads its config by itself when a file it reads changes.
pacman replaces Simurvan's Hyprland files one at a time; a reload that
fell between two of them found `/usr/share/simurvan/hypr/simurvan`
missing, kept the error and the emergency key bindings, and only a
restart cleared it (seen on a Nitro 5, 2026-12-25).

## Decision

1. **The size first.** `simurvan update --dry-run --json` gives each
   package's download in bytes (`size`), the packages that come along and
   are not installed yet (`also`), and the whole download (`download`),
   from `pacman -Sp` against the same copy of the databases the dry run
   read (`checkupdates` is told where it is: `CHECKUPDATES_DB=
   /tmp/checkup-db-UID`). No root, nothing downloaded. A size pacman
   cannot give is left out; it never fails the check.
2. **Each step said, never read from pacman's words.** `simurvan update
   --progress` prints one line per step, `simurvan-progress {json}`:
   `sync`, `download` (bytes done and total), `snapshot`, `install`
   (packages done and total, and the last), `check`, then `done`. The
   download is watched by the package files growing in pacman's caches
   (each whole file counts its size, a `download-*/FILE.part` what is
   written); the install by the `[ALPM] upgraded|installed|removed|...`
   lines pacman writes to its log as each package is done, which are
   English in every locale. A watch runs on its own thread every 250 ms
   and stops with its step. Without `--progress` nothing extra runs and
   nothing is printed: a terminal update reads as before.
3. **A restart only for what needs one.** The last line says why:
   `kernel` (the running kernel's modules are gone), `microcode`
   (`intel-ucode`, `amd-ucode`: loaded only at boot) or `graphics` (an
   NVIDIA package: its module and libraries must match, and the module in
   use cannot be replaced), else none. Hyprland, the shell, systemd, Mesa
   and apps start new on their own, so they ask for nothing.
4. **The panel shows it plainly.** Before: "12 updates", then "184 MB to
   download · 3 new packages come along · checked at 03:40", and each
   package with what changes (`new`, `leaves`, or the versions without
   their release and epoch: `6.18.1 → 6.18.2`) and its size; eight, then
   "Show all". While updating: the step in words, its count on the right
   ("84 MB of 184 MB", "7 of 12"), one bar for how far (a step with no
   count sweeps), the package installed last, and the four steps with the
   one now in the accent. After: "Restart to finish?" with the reason
   under the headline and two buttons, Later and Restart now, only when
   the update said a restart is needed; Later leaves a Restart row.
5. **The shell starts again on its new files**, after the update and
   never during it (the update runs under it; stopping the shell would
   stop the update): when the `simurvan` package changed and no restart
   is needed, the panel runs `simurvan restart shell` 1.5 s after the
   update ends.
6. **`simurvan restart shell`** (and `wifi`, `bluetooth`, `sound`): the
   System panel's own restarts by a short name. The shell's first reads
   Hyprland's config again (`hyprctl reload`), so a kept config error
   goes with it.
7. **Hyprland reads its config again after the transaction.** A pacman
   hook (`92-simurvan-desktop-reload`, on any change under
   `usr/share/simurvan/hypr/`, after the transaction) runs
   `desktop-reload`, which reloads every running Hyprland as the user it
   runs as, five seconds each at most; nothing it meets stops the
   transaction. Whatever a reload half way through found, the last one
   finds every file.

8. **The update's own window.** Update now opens a square window in the
   middle of the screen in use (`shell/bar/UpdateWindow.qml`): the count
   and the download size large, chips for upgraded, new and leaving, the
   list grouped. Once it runs, the list is one column in the order pacman
   downloads (`queue` line), each package with a bar for its own bytes
   (`files` in each `download` line, read from pacman's caches), then a
   tick when its install line comes. The four steps are a path
   (`shell/components/UpdateSteps.qml`, shared with the panel): done
   nodes filled with a tick, the step now in the accent, the line between
   them filling. Its mark is the refresh arrows in the theme's accent.
9. **Each run answers for itself.** Every run the panel starts ends with
   its own `done` line, an up-to-date or unchanged one too. The panel
   resets that run's answer when it starts, keeps a restart that waits
   (a "Later") until the restart, and starts the shell again only when no
   restart waits and no check, update or roll back is running. A run
   without snapshots is watched like one with them. `--progress` only
   says a run: with `--retry-pending` it still retries only what is due.
   Each install pass opens with a line naming no package, and its ticks
   start afresh; a retry that holds a kernel back counts only what it
   installs. The install is watched in the log pacman is set to write
   (`LogFile`) from pacman to the end of the state facts, so base
   packages those install are ticked too, while the step stays the
   check. A run without snapshots says its sync and download like one
   with them. An update that is undone or stops ticks nothing.

## Consequences

- Before an update a person sees how big it is and what it changes.
- While it runs, the panel shows what is happening and how far it is, in
  words that never depend on pacman's output or locale.
- A restart is asked for only after a new kernel, microcode or NVIDIA
  driver; nothing else interrupts the day.
- The config error after an update is gone without a restart, and
  `simurvan restart shell` brings the whole shell back by hand.
- The download count is coarse when pacman downloads several files at
  once and one comes from a cache server not in the list; it never goes
  past the total.

## Not checked

- A real update on hardware with the panel open (the progress lines are
  tested on their own and in the CLI's tests).
- The hook on a real transaction that changes the Hyprland files while a
  desktop runs.
- `checkupdates`' own behaviour with `CHECKUPDATES_DB` on the installed
  pacman-contrib.
