# ADR 0324: Every program the system runs comes on the medium

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0233 (the essential apps come on the medium), ADR 0087 (the block image), ADR 0222 (every machine is the same machine)

## Context

Saman (2026-12-25): every package and every dependency each feature
needs (the screens' brightness, and the rest) must be on the ISO, so an
install without a network never breaks on a missing program or a
dependency.

The install already lays down only what the medium carries: the package
list (`installer/packages/base.txt` and the lists of
`crates/simurvan-system/src/baseline.rs`) is resolved with its
dependencies when the ISO is built, and the block image holds the result.
What nothing held was the other side: that every program the shell, the
`simurvan` commands, the session scripts, the desktop's keys and the
system's units start is in a package of that list. A feature that starts
a new program, or a package taken out of the list, would leave a button
that does nothing on an offline machine, and no check would say so.

Read against the pinned snapshot (2026/11/29) on 2026-12-25, all 103
programs found are installed today; this keeps it that way.

## Decision

1. **`packaging/programs.tsv`**: one row per program the installed
   system runs: the program, the package whose `/usr/bin` has it, and
   the listed package that brings it (itself, or one whose dependencies
   do: `base` for coreutils, systemd and the rest; hyprpolkitagent for
   polkit's `pkexec`). It is written from the pinned snapshot's `.files`
   databases (`tests/offline_programs.py ROOT --table core.files
   extra.files`), not by hand.

2. **Found in the tree, not remembered** (`tests/offline_programs.py`):
   the programs the shell's processes start (`command:`, `command =`,
   `cmd =`, `execDetached(`, a page's `commands` map, and what an
   `sh -c` script runs: every string of its script argument, in either
   quote style, each branch of a conditional), the programs the crates
   start (`Command::new` and the runners' first argument), the programs
   of the session scripts (`system/usr/share/simurvan/bin`), hypridle's
   commands, the desktop's keys and autostart (`hypr/*.lua`), and the
   units' `Exec` lines. The installer and the rescue
   (`simurvan-installer`, `simurvan-install-core`) run on the live
   medium, whose own set carries them, and are not read.

   A bash script is read as bash reads it, not word by word: a line
   continued with a backslash or inside an open quote is one command (a
   multi-line awk program is one argument); a here-document's body is
   text; quoted words are arguments, while a `$( )` inside double quotes
   runs; arithmetic and a case's labels run nothing; a comment is cut at
   a `#` that starts a word outside quotes. The programs are the words in
   command position (at a line's start, after `;`, `|`, `&`, `$(`, a
   group's `{`, a subshell's `(`, and after `if`, `elif`, `while`,
   `until`, `then`, `do`, `else` and `!`; never an array's `=(` or a
   `${ }`), the program after a command that runs another
   (`exec -a NAME`, `timeout DURATION`, `setsid`, `nice`, `time`), a
   program `command -v` looks for, a program held in a variable the
   script runs (`HYPRLOCK=${...:-hyprlock}`, then `"$HYPRLOCK"`) and the
   first word of an array the script runs in command position
   (`run=(Hyprland)`, then `exec ... -- "${run[@]}"`), capitals kept.
   Each of these is a case of the test, so the reading cannot narrow
   unseen (Greptile and Graphite on #381: the capture controls'
   single-quoted scripts, a plain double-quoted one, the session's array
   and a program after `if` or `while` had escaped earlier readings).

3. **Held in CI** (`tests/offline_programs_test.sh`, the Shell job): a
   program run anywhere without a row fails, naming the file; a row
   whose bringing package the install does not list fails, so taking a
   package out of the list fails while a feature still runs its
   program; a row nothing runs any more fails, so the table stays
   exact; a program twice fails.

4. **Held in every ISO build** (`root_programs` in `iso/root-image.sh`,
   called by `iso/make-image.sh` on the built root): each program of the
   table is an executable in the built root's `/usr/bin`, or the build
   stops and names the program, its package and what brings it. This is
   the real system, not a reading of it: a dependency a package dropped
   in a new snapshot is caught here.

5. **New features add their programs here**: a feature that starts a new
   program adds its package to the install's list (with the reason, as
   the lists already do) and regenerates the table; the fingerprint
   reader (`fprintd`, its own ADR) is the first.

## Consequences

- No feature's button can depend on a program the medium does not
  carry without a red check, in CI and in the ISO build.
- Dependencies are the snapshot's: when the snapshot moves, the table is
  written again from its databases and the ISO build checks the result.
- Programs started some other way (a D-Bus activation, a program named
  only in a config read by another program) are not found by the reading;
  the ISO E2E's own checks stay the guard for those.
