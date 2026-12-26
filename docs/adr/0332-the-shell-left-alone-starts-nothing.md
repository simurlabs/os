# ADR 0332: The shell left alone starts nothing

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0312 (the menu starts no program on open), ADR 0036 (live Wi-Fi and power profile in the shell), ADR 0195 (Appearance, By hour)
- Changes: `crates/simurvan-cli/src/status_wake.rs` (new), `crates/simurvan-cli/src/shell_cmds.rs` (`status`), `crates/simurvan-status/src/lib.rs` (`Helpers`, `read_with`), `shell/services/Projects.qml`, `shell/services/Appearance.qml`, `shell/services/AppearanceLogic.js` (new), `tests/shell_idle_test.sh` (new), `.github/workflows/ci.yml`, `packaging/programs.tsv` (git, from the install's developer set, now that the shell asks it where a project keeps HEAD)

## Context

Alpha 3, item 7.3: no process started in 30 s of idle. Every program the
shell starts on a clock wakes the processor, forks and execs whether or
not anything changed, which costs battery on a laptop left on the desk
and makes the machine never quite still.

Measured first, on main 2cc6c974, the real shell in headless sway under
`strace -f -e trace=execve`, left alone for 160 s:

- `simurvan status --watch` started `nmcli -t radio wifi` (and, connected,
  `nmcli device wifi list`) and `powerprofilesctl get` every 30 s: its
  "helper" reads, a fallback for what the shell already reads live from
  D-Bus (ADR 0036).
- With any project in system.toml (the first is current by default),
  `git status` ran every 5 s, forever (`Projects.qml`).
- With By hour on, `simurvan appearance tick` ran every minute, though the
  theme changes twice a day.
- The update check at two minutes and every six hours (`Updates.qml`) is
  a task the person asked for, not a poll, and stays.

Nothing else: the Bluetooth agent and the drives watcher wait on the bus
for their daemons (ADR 0264, ADR 0316); they only start again when there
is no system bus at all, behind a growing wait.

## Decision

1. **The status watch reads helpers when the bus speaks.** It listens on
   the system bus first (`status_wake::listen`), then reads Wi-Fi and the
   power profile once, then again only after a signal:
   `NetworkManager`'s `PropertiesChanged` and `StateChanged` on its root
   object (the radio, the connection in use, its state);
   `PropertiesChanged` from power-profiles-daemon under either of its
   names (`net.hadess.PowerProfiles`, `org.freedesktop.UPower.PowerProfiles`);
   and `NameOwnerChanged` for each of those names (a daemon started late,
   restarted or gone). A signal only says "read again": what is shown is
   what the programs then say, so a signal from anyone else costs one
   read, never a wrong value. Signals within 250 ms of the first are one
   read, and no more than that: the window ends at a deadline, never at
   silence, so a steady stream cannot hold back the file reads. A part
   left empty while its daemon owns its name on the bus (a call that timed
   out, a daemon still starting) is read again after 2 s, then twice as
   long each time up to 5 min, until a read comes back whole; a part whose
   daemon is not on the bus is not tried again, since its coming is a
   signal of its own. Only where there is no system bus, or the connection ends, does
   it fall back to `--helper-interval`. The signal strength of the network
   in use is not followed here; the shell reads it live (Quickshell's
   Networking), and this reading is its fallback. Do not disturb, a file of
   ours (ADR 0194), moves to the fast tick's file reads.
   Found by the live gate below: a watch writes only on a change, so with
   nothing changing it never learned that the shell had exited, and every
   restart of the shell left one behind (36 were running in the preview
   sandbox). It now leaves when it is given to another parent.
2. **The project's git status is read on events.** When the project
   changes; when git writes HEAD or the index (a commit, a checkout, a
   stage: watched, not polled) where git itself says they are (`git
   rev-parse --absolute-git-dir`, once per project: a linked worktree or a
   submodule keeps them away from a `.git` that is only a file); and when the desktop says
   something happened (Hyprland's `activewindowv2`, `windowtitlev2`,
   `workspacev2`: a window focused, an editor's title changing as it
   saves, another workspace), which is when files edited in place are
   worth counting again. A burst is one read (400 ms), never two at once. A project
   that is not a repository yet has its folder watched for `.git` to
   appear. Simurvan's Neovim puts `+` in its title while a file has unsaved
   changes (`%t%( %M%) — Neovim`), so editing and saving are title
   events.
   `--no-optional-locks` keeps the read from writing the index, so it
   never wakes its own watch.
3. **By hour is decided in the shell.** `AppearanceLogic.js` holds the
   backend's own rule (`theme_at`: Porcelain from the day's time, Night
   from the night's, across midnight either way). The minute timer stays,
   with no process: the backend is asked only when the theme due is not
   the one applied (the theme file's own name, never the backend's
   "showing", which is worked out from the clock too), so at the hour it
   changes and once at the start when the shell was not running across
   that hour; a swap that did not take is asked again after 2 min, then
   twice as long each time up to an hour, never every minute. A saved time
   is read as the backend reads it (`8:030` is 08:30), so both agree on
   the hour.
4. **A live gate.** `tests/shell_idle_test.sh` (`SHELL_IDLE_LIVE=1`, its
   own CI step that fails on a pull request too) runs the real shell in a
   headless compositor, on a bus of its own standing for the system bus,
   with a project open in a git repository that has a change in it,
   under strace. After 15 s to settle, 35 s left alone must start no
   program at all, a failed exec along `PATH` included; any one fails the
   step, named. Like ADR 0312's, it is a count, not a time, so a shared
   runner's noise does not move it.

## Alternatives rejected

- **Longer intervals.** Every 5 minutes is still a program every 5
  minutes, and a slower panel; the right number of reads with nothing
  changing is none.
- **Dropping the helper reads.** The shell's live values need the D-Bus
  services up; the reads are what it shows before that and without them.
- **inotify on the whole project tree.** It would count an edit at once,
  but watches grow with the tree (a `node_modules` runs into the
  kernel's limit), and the island needs the count when the person looks
  up, which the desktop's events already say.
- **A timer to the exact minute of the next swap.** A timer runs on a
  clock that stops during suspend, so it would fire late after a night
  closed; working the minute out each minute costs nothing.

## Consequences

- Left alone, the shell starts nothing; the processor stays asleep
  between the events that matter. No saving is claimed until it is
  measured on a real laptop.
- A change made outside the shell (`nmcli radio wifi off`,
  `powerprofilesctl set`) still shows: the daemons announce it.
- A file edited in a project and saved shows in the island's count when
  the editor's title changes or the person moves to another window,
  rather than within 5 s.
- Not checked on real hardware: the bus signals of a real
  NetworkManager and power-profiles-daemon; the gate runs with neither
  on its bus.
