# ADR 0230: A folder becomes a project in one key

- Status: proposed (2026-12-17)
- Date: 2026-12-17
- Builds on: ADR 0187 (the New project panel, `simurvan project add`), ADR 0208 (quiet panels, key hints once the keyboard is in use), ADR 0228 (every panel tested on the installed system), ADR 0229 (KeyChord, the SUPER diamond)
- Changes: ADR 0187's New project panel (a folder field, a list of git folders by name, a name field, Add)

## Context

The New project panel (SUPER+Ctrl+N, the rail's +, the menu) asked for a
folder, listed the git folders three deep in home sorted by name (found by
`find` from QML), made a name from the folder, and added the project with
`simurvan project add`; the project opened only once the list was read
again. It said nothing about the folder (is it a repository, which branch,
was it touched lately), hid folders already projects, said a name was
taken only after Add failed, and showed raw errors. Saman asked for it to
be "very useful", first of the panels: the fastest, clearest way to turn a
folder into a project and open it, in the language of the other panels
(answer first, large type for the main fact, chips, no description lines,
line icons, theme colours only, digits for its tools, nothing polling while
closed).

## Decision

1. **The answer first.** A band at the top says, large (26 px), the folder
   that will become the project (home as `~`), and under it chips with only
   what the machine says: its branch (the commit's first 7 hex when
   detached, "No branch yet" before the first commit), when git last saw a
   change ("changed 3 hours ago": the newest of `.git/logs/HEAD`,
   `.git/index` and `.git/HEAD`), "Folder, no git", "No such folder", or
   "Already a project". Its button says what Enter does: "Add ketab" or
   "Open simurvan".
2. **The git folders as rows**, newest change first: the folder's name, the
   folder it is in, its branch and how long ago; one already a project
   shows a check and "Project <name>", and Enter opens it instead of adding
   it. The first row is chosen when the panel opens, so SUPER+Ctrl+N, Enter
   makes the folder worked in last a project. 1 to 9 choose a row while
   nothing is typed (once something is, a digit is typed), ↑↓ move, a click
   chooses, a double click goes. Typing words keeps the folders whose path,
   project or branch has them; a path (`/` or `~`) is that folder, said in
   the band once `simurvan project folder` answered for it (120 ms after
   the last key), and Tab completes it to what its next folders share.
3. **The name** is made from the folder (a-z, 0-9 and `-`, at most 32) and
   can be typed over; a folder already a project shows its name. A name
   another folder's project has is said at once under it ("“web” is
   already the project at ~/archive/web"), as is a name that is not valid;
   Enter then goes to the name.
4. **Enter adds and opens.** `simurvan project add` writes the project
   (unchanged: the whole system.toml checked first), the panel closes and
   the project opens on its workspace `p:<name>` at once, with a terminal
   in its folder the first time (Projects.openProject, as before); the
   list follows system.toml as it did. What `project add` refuses is said
   in plain words ("~/x is not a folder", "Could not save it: Permission
   denied", "Your settings have a mistake, so nothing was added: …").
5. **Found in Rust, bounded.** `simurvan project suggest` (new) walks home
   breadth first, three folders deep, at most 4000 folders and 400 ms,
   keeps the 60 newest, skips hidden folders, symlinks, `node_modules`
   and a repository's inside, follows a worktree's `.git` file, reads the
   branch and times from git's own files and runs no git process; it marks
   each folder with the project it already is (system.toml, `~/`
   expanded, a trailing `/` or a symlink is the same folder). `simurvan
   project folder PATH` (new) says the same of one folder, with `next`,
   the folders a typed path goes on to. The panel runs `suggest` once as it
   opens; it is loaded only while open, so nothing runs or polls while it
   is closed. The QML `find` is gone: it had no time bound, sorted by name
   and could say nothing about a folder.
6. **What can be plain is plain:** `shell/services/ProjectLogic.js` (the
   name from a folder, `~`, the rows for what is typed, the digit's row,
   the folder the panel is about, the time in words, the chips, the name's
   problem, what Enter does, Tab, the plain errors, the keys at the foot),
   run by the test with node. The keys at the foot are KeyChord caps.

## Consequences

- `Projects.pending` is gone: the panel opens a project it added at once.
- "changed" is git's last record of a change (a commit, a checkout, the
  index written), not the newest file in the folder: reading every file's
  time would not be bounded.
- A folder name that starts with a digit cannot be found by typing that
  digit first while there are that many rows (the digit chooses a row);
  typing any letter first, or a path, finds it.
- A home with more than 4000 folders three deep, or a slow disk, gives the
  folders found in 400 ms; typing a path still reaches any folder.
- Not verified on a real compositor session in this change: Enter's add
  and open on Hyprland (the previews run the shell under a headless
  compositor without Hyprland; the installed-system test now checks it).

## Tests

`tests/shell_project_test.sh` (new, 32 checks; 29 fail on the commit
before, the three that pass are rules it already kept): the band's text and chips, the time in words, the rows
for words and paths, digits, the chosen folder, Tab, an existing project
opened, the name and its clash, what Enter does, the plain errors, the
bounds of the walk, no polling, KeyChord caps, Theme colours only, this
record. `crates/simurvan-cli`: unit tests of `project_panel` (the branch
from HEAD, newest first and projects named, the bounds in depth, folders,
time and kept, hidden and repository insides skipped, a worktree's `.git`
file, a missing and a plain folder, a trailing `/`, Tab's next folders) and
`project_suggest_and_folder_answer_the_new_project_panel` in tests/cli.rs
(fails on the commit before: no such subcommand).
`tests/panels_e2e_test.sh`: the guest makes a git folder in saman's home,
checks `simurvan project suggest` has it, types its name and Enter in the
panel, and reads back the project in `simurvan project list` and the
workspace `p:<name>` focused in Hyprland with a terminal on it; system.toml
is put back after (5 checks fail on the commit before).
`tests/actions_test.sh`: New project stays SUPER+Ctrl+N,
in the Projects group.
