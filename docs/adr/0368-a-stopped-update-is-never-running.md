# ADR 0368: A stopped update is never running, a lost connection is said plainly, and the window has speed and what is left

- Status: proposed (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0019 (every package fetched before the pre snapshot), ADR 0120 and 0154 (signals held, recovery), ADR 0338 (progress lines for the Updates panel)
- Changes: `simurvan update` (settles what a killed update left; says a pacman lock no process holds as left behind, never as running; a lost connection is its own error), `simurvan update --status` (new), the update lock (its owner written to `/run/simurvan/update-owner`), `simurvan-progress` lines (`speed`, `left`, `phase`)

## Context

Item 5 of Saman's list (2026-12-29): a network drop in the middle of an
update must end in a clear, managed message, and an update that hung or
was killed must never later show as "running".

What the code did before this ADR:

- A drop while the databases synced was retried three times, 20 s apart,
  then said as "a repository is unreachable, or is being published right
  now"; a drop while `pacman-fetch` downloaded was said as a download *or*
  a refused transaction (NVIDIA's modules, ADR 0043). Neither said the
  network was gone, though nothing had changed (ADR 0019).
- The update lock is a `flock`, so it goes with its process: a killed
  update never held it after death. But its journal stayed unfinished, and
  every later update refused with "an earlier update did not finish. Run
  `sudo simurvan update --recover` first", which only a terminal (or the
  next boot) could clear. A pacman killed with -9 left `db.lck`, and every
  update refused with "pacman is running" until someone removed it by
  hand. From the Updates panel both read as an update still in the way.
- No reader without root could ask whether an update was running: the lock
  is in root's private directory.
- Progress lines had bytes done and total and each package's bytes, but no
  speed, no bytes left, and nothing between the download and the first
  installed package (pacman checking packages, running hooks).

## Decision

1. **A lost connection is its own error.** When `pacman -Sy` or
   `pacman-fetch` fails, NetworkManager's `Connectivity` is read
   (`busctl`, as `simurvan system online` does). None, a captive portal or
   limited (1, 2, 3) is `Error::Offline`: "Connection lost — nothing was
   changed. Update again once you are back online", at once, with no
   retries left to wait through. Unknown, no NetworkManager or no answer
   proves nothing, and the failure is said as before. Every package is
   fetched before the pre snapshot (ADR 0019), so this error is always
   before any change, and running the update again is safe: nothing is
   half applied, and no journal is written.
2. **A stopped update is settled by the next one.** `simurvan update`
   holds the update lock before anything else; a journal that is still
   unfinished then belongs to a process that is gone. The update does what
   `--recover` does (and still does at boot): closed when it stopped
   before pacman, kept when it was checked, undone back to its pre
   snapshot otherwise, and says which on stderr; as `--recover`, it then
   makes the normal boot entry the default again at once, whatever the
   update does next. A pacman still holding its lock is waited for
   ("pacman is running; update again when it is done"). An undo that left
   the running kernel without its modules asks for a restart instead of
   updating, and writes `/run/simurvan/update-restart` so every later
   press asks again until the restart empties `/run`. A rollback cut off is left to its
   own message, as before. `simurvan apps remove` keeps refusing until an
   update or the boot has settled it.
3. **A pacman lock no process holds is said as left behind.** `db.lck`
   that no process has open (`/proc/*/fd`, as ADR 0154 reads it) and that
   is at least 30 s old is refused as "no pacman is running, but one that
   was stopped left /var/lib/pacman/db.lck behind; nothing was changed.
   Remove it with `sudo rm /var/lib/pacman/db.lck`, then update again",
   never as pacman running. It is not removed by Simurvan: a removal by
   name can take the lock of a pacman that made it again meanwhile, and
   no rename or second look closes that window (review on #426). A lock
   held or made a moment ago is "pacman is running". The killed update's
   own lock is still removed by its undo, as `--recover` always did.
4. **The lock names its owner.** Whoever takes the update lock (an update,
   recovery, rollback or boot change) writes `/run/simurvan/update-owner`
   with its pid and start time (`/proc/PID/stat` field 22), and removes it
   before it unlocks. `simurvan update --status` prints
   `{"running":bool,"pid":N|null}` without root: running only when that
   process is alive (not a zombie pkexec has yet to collect, state `Z`,
   `X` or `x`) *and* started at that time, so a record a killed holder
   left, or a pid used again since, is not running. The record is made
   0644 before it is written and renamed into place, and the folders
   above the lock's private one are made 0755 when they are missing,
   whatever the umask of whoever started the update. `/run` is
   empty at every boot. A second `simurvan update` names the holder:
   "another `simurvan update` is running (process N)".
5. **Progress for the update window.** Download lines add `speed` (bytes
   a second over the last 3 s, a count that goes back starts afresh) and
   `left` (bytes still to come); a stall is said as the speed falls even
   when no file moved. Install lines add `phase`: `verify` from the start
   of the pass until pacman logs `transaction started`, `install` from
   then (a line of its own at that start), `hooks` once a hook runs or the
   transaction is logged completed after the packages. A phase line names
   the last package done, never none once one is done, since a line naming
   no package starts a new pass in the panel. Each
   package's bytes and size were there already (`queue`, `files`). The
   panel reads none of the new fields yet: the window that shows them is a
   separate change, proposed for Saman's review first.

## Consequences

- From the panel a dropped network is one plain line, and pressing Update
  again later carries on; a killed or hung-and-stopped update no longer
  blocks the next one or reads as running.
- An undo that once needed a terminal or a reboot now runs on the next
  update press. It is the same undo `--recover` runs at boot, on the
  same checks; one that fails stops the update with the snapshot to roll
  back to, as before.
- The owner record costs one small write per lock; if it cannot be
  written the lock holds all the same and `--status` says not running.
- A reader can tell a running update from a stopped one without root; the
  panel's own run stays tied to its own `pkexec` process.
