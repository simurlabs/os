# ADR 0369: The update window, larger and clearer, with each package's version change

- Status: accepted (2026-12-29; Saman approved the renders: "clean and beautiful")
- Date: 2026-12-29
- Builds on: ADR 0338 (the update's own window and its progress lines), ADR 0367 (the menu's look on the bar and panels), ADR 0368 (speed, left, phase; Connection lost; the lock's owner record), ADR 0312 (no program on open)
- Changes: `shell/bar/UpdateWindow.qml` (its running view replaced), `shell/services/Updates.qml` (speed, phase, the package moving most, the owner record read by files), `shell/services/UpdateLogic.js`, the `queue` progress line (each package's `from` and `to`)

## Context

Item 5 of Saman's list (2026-12-29), part 2: the update window must be
larger and clearer. ADR 0368 gave the progress lines the download speed,
the bytes left and pacman's phase; nothing showed them. The window was a
square of at most 640 px whose running view was a step title, a bar, the
step dots and rows with versions and accent bars, under a header with an
icon and a subline. Saman approved HTML mock renders of the window,
shared with him outside the repository with the design files (three
numbers, "Left of" the total), then asked (10:40) for each row to show its
version change, old to new, muted after the name. The pull request that
builds it (#428) carries offscreen renders of this QML.

## Decision

1. **760 × 580**, never past 92 % of the screen's width or 80 % of its
   height. Its name alone at the top, "System update": no icon, no
   subline, no close icon, no key-hint footer. A 1 px border in the
   theme's border colour; corners from the theme.
2. **Three numbers, nothing else**, large: the download speed, the size
   left ("Left of 386 MB") and the packages downloaded ("2 of 14"). One
   accent bar under them for the whole update, the window's one light;
   with no count (the lists, the snapshot, the check) the same bar
   sweeps.
3. **One row per package**: its name; its version change after it in the
   muted colour ("6.18.2 → 6.18.3"; the whole versions when only the
   release moved, "1.0-1 → 1.0-2"; the coming version alone for a
   package not there yet), elided in the middle and never wrapped; on the
   right its bytes ("90.4 MB / 141 MB") with a thin neutral bar while it
   downloads, a tick when done, its size alone while it waits. The
   package whose bytes grew most in the last line is the lit row (a
   neutral fill), kept in view.
4. **The versions come with the queue line.** `pacman -Sp` prints with
   `%n %v %s %l`, so each package's coming version is the transaction's
   own, read after the lists were synced; the installed one is read from
   `pacman -Q` (the local database). The `queue` line carries `from`
   ("" for a package not installed) and `to`; the window prefers them over
   the check's, which may be older. A local database that cannot be read
   leaves `from` empty, never the download unwatched.
5. **Installing**: the numbers become the phase ("Checking packages",
   "Installing", "Finishing up", or the snapshot and the check by name)
   with "Downloaded 386 MB", and "8 of 14 / Packages installed"; rows
   read Installed, Installing or Waiting and the list follows the package
   installing. The pass names its own targets first (a `targets` line:
   what the transaction brings less what a retry holds back), so the
   package lit as installing is always one of them; a held back package
   reads "Held back", and with no targets known none is lit (CodeRabbit
   on #428).
6. **Connection lost**: the numbers give way to one danger-coloured mark
   and "Connection lost" / "Nothing was changed. Update again once you are
   back online."; Close and Update again (the default).
7. **Done**: "Up to date", "14 packages, 386 MB", every row Installed,
   Close. A restart, when needed, keeps Restart now and Later. Only what
   the install logged is counted and said Installed: a package the update
   held back (a kernel whose modules did not build) reads "Not updated",
   and the headline is then "Updated" with "12 packages, 340 MB · 2 not
   updated" (Greptile on #428). When only the epoch moved, the row shows
   the whole versions.
8. **A dead update never shows as running.** The window's running view is
   tied to its own `pkexec` process, as before. An update started
   elsewhere is read from the lock's owner record
   (`/run/simurvan/update-owner`) and that process's `/proc/PID/stat`,
   both with FileView, on opening and every 2 s while the window shows and
   nothing of its own runs: running only when the process lives, started
   when the record says, and is not a zombie (the same rule as
   `simurvan update --status`). No program is started for it.
9. **Keyboard first**: the default button has the focus; Enter presses
   it, Escape closes the window (or hides it while the update goes on).

## Consequences

- The ready view (before Update) keeps its numbers and rows in the same
  look: packages and the download, then each package's version change and
  size.
- The step dots (`UpdateSteps`) stay in the Updates panel only.
- An update run in a terminal shows as "Updating elsewhere" in the window
  instead of offering Update; its own refusal still names the holder.
