# ADR 0351: A clean restart after an update

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0338 (an update you can watch), ADR 0161 (the shell kept up), ADR 0218 (the System panel's restarts)
- Changes: `system/usr/share/libalpm/hooks/91-simurvan-desktop-pause.hook` (new), `system/usr/share/libalpm/hooks/92-simurvan-desktop-reload.hook`, `system/usr/share/simurvan/bin/desktop-reload`, `system/usr/share/simurvan/bin/shell-after-update` (new), `shell/shell.qml`, `shell/services/Updates.qml`, `shell/bar/UpdateWindow.qml`, `shell/services/UpdateLogic.js`, `crates/simurvan-cli/src/system_panel.rs`, `tests/update_restart_test.sh` (new), `.github/workflows/ci.yml`

## Context

After an update finished, Quickshell and Hyprland errors could still show.
The causes, each seen in how the session meets a transaction:

1. **Quickshell reloads by itself.** It watches its own files and reloads
   when one changes. pacman replaces the shell's QML one file at a time, so
   a reload between two finds a type or module missing and shows the error.
2. **Hyprland reloads by itself** in the middle of the transaction too.
   ADR 0338's post-transaction reload clears a kept error, but the error
   shows first, and only for changes under `usr/share/simurvan/hypr/`.
3. **The shell started again only after a panel update of `simurvan`.** A
   new Quickshell or Qt left the running shell on old code lazy-loading new
   plugins and QML modules (a Qt ABI change), and an update from a terminal
   or plain pacman started nothing again.
4. **A replaced Hyprland binary** keeps running the old compositor, which
   errors on config keys added since. Reloading it (the hook, and
   `simurvan restart shell`'s own `hyprctl reload`) showed those errors.

## Decision

1. **Before the transaction** a hook (`91-simurvan-desktop-pause`, on
   Simurvan's Hyprland files, the shell's files, `usr/bin/Hyprland`,
   `usr/bin/quickshell`, `usr/lib/qt6/*`, `usr/lib/libQt6*`) runs
   `desktop-reload --pause`: every running Hyprland, as its own user,
   stops reloading by itself and hides config errors; each one that
   answered is marked `simurvan-paused` in its own instance dir
   (`$XDG_RUNTIME_DIR/hypr/<signature>`).
2. **After the transaction** (`92-simurvan-desktop-reload`, same targets)
   `desktop-reload` reads each Hyprland's config once, with every file in
   place. The reload itself gives back its own reload and errors as the
   config sets them (a value set by `hyprctl eval` does not outlive a
   read), so a `user.lua` that keeps either one on is respected; nothing
   forces them off. A desktop that read its config loses `simurvan-paused`.
   A Hyprland whose binary was replaced (its process's `exe` reads
   `(deleted)`) reads nothing and stays paused; its instance dir gets the
   mark `simurvan-desktop-stale`, so a later Hyprland in the same login
   (a runtime dir kept alive by another login) never inherits it. Every
   session with a
   desktop gets `simurvan-shell-stale`. Nothing restarts inside pacman or
   as root.

   **Neither hook can hold pacman.** Every `hyprctl`, `runuser`, `id` and
   mark is bounded by `timeout`; a desktop that does not answer is
   skipped (not marked paused, not reloaded again); `hyprland.lock`, which
   its user owns, is read only when it is a regular file, by a bounded
   `head -c 32` (a pipe put there, or swapped in after the check, cannot
   block a root hook); the whole run stops touching desktops after 30 s;
   and it always exits 0, so it never fails the transaction.
3. **The installed shell never reloads its files by itself**
   (`Quickshell.watchFiles = false` when it runs from `/usr/`); a copy run
   from a checkout still reloads as it is edited.
4. **One way the shell starts again.** The shell looks for its marks every
   two seconds (a stat of a missing file) and not while an update runs.
   On `simurvan-shell-stale` its existing wait (no check, update or roll
   back running, no restart waiting) runs `shell-after-update`, which waits
   until pacman's lock is gone, lets the files settle 1.5 s, takes the mark
   with one rename (whoever gets it restarts; every other caller leaves),
   and runs `simurvan restart shell`; a restart that fails puts the mark
   back for the next look. So the shell restarts exactly once
   after the whole transaction, after an update from the panel, a terminal
   or pacman, never mid-transaction. The panel's own restart after
   `simurvan` changed goes: the mark covers it.
5. **A replaced Hyprland asks, calmly.** On `simurvan-desktop-stale` the
   panel and the update window (its outcome too, not only its line) show "Restart to finish?" with "The new
   desktop starts after a restart."; Later and Restart now as for a
   kernel. Nothing logs out by itself. `simurvan restart shell` skips its
   `hyprctl reload` while its own Hyprland's mark is there
   (`HYPRLAND_INSTANCE_SIGNATURE`). The marks live in the session's
   runtime dir, so a restart or a new login clears them.
6. **A desktop left paused is resumed.** PostTransaction hooks do not run
   when a transaction fails. The shell also looks for its Hyprland's
   `simurvan-paused`; `shell-after-update --resume` waits for pacman's
   lock to go and, if the mark is still there (the post hook never ran or
   the desktop did not answer it), reads the config once (bounded) and
   drops the mark. Never a replaced Hyprland: the post hook swaps its
   paused mark for the stale one, and `--resume` leaves any instance with
   `simurvan-desktop-stale` alone.

## Consequences

- No Quickshell or Hyprland error between the download and the end of an
  update, and a new shell, Quickshell or Qt is in use right after it.
- A Hyprland upgrade keeps the running desktop untouched until the person
  restarts.
- An update whose transaction fails part way, or a pacman killed
  outright, leaves no desktop paused once the shell sees its mark.
- Not addressed: pacman could take its lock again between the helper's
  last look and the restart; the restart is then the ADR 0161 safe one,
  and Quickshell's own reload is off, so no half-read files show.

## Not checked

- A real pacman transaction on hardware with a desktop running.
- A real Hyprland upgrade (the `(deleted)` path is tested with a stub
  `/proc`), and `hyprctl eval` with these options on the shipped Hyprland.
