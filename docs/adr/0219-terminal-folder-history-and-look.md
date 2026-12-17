# ADR 0219: The terminal: it starts in the folder in front, Up searches what you typed, and a quiet look

- Status: proposed (2026-12-17)
- Builds on: ADR 0028 (where Simurvan's files live, setup-user), ADR 0080 (the theme at login), ADR 0196 (keys from actions.json)

## Context

Saman (2026-12-17) asked for the terminal to work as a person expects:
typing the start of a command and pressing Up should bring back only the
earlier commands that begin so; a terminal opened while Files shows
Downloads should start in Downloads; and its look should be cleaner than
the terminals he had seen, with nothing cluttered, harsh or moving.
Simurvan's terminal was foot with a font and padding, a blinking cursor,
and bash as Arch leaves it.

## Decision

1. `simurvan here [--show] -- <program>` (Rust,
   `crates/simurvan-cli/src/here.rs`) starts a program in the folder of the
   window in front. For Files (Nautilus) it reads Files' own
   `OpenWindowsWithLocations` property on D-Bus (never starting Files) and
   takes the folder whose name is the window's title, the newest window
   first when two share a name, or the only folder when one window shows
   one. For any other window it takes the folder of the window's newest
   child when that child leads its own session on a terminal and is a
   shell `/etc/shells` lists, so a browser's helper never counts. Only
   local folders that exist are used; anything else is the home folder.
   Nothing is passed through a shell.
2. SUPER+Return runs the terminal through it (`here:terminal`), and
   SUPER+E opens Files on that folder (`show:files`, the folder as the last
   argument). A terminal in front gives Files its folder, and Files in
   front gives a new terminal its folder.
3. `/usr/share/simurvan/bash/bashrc`, read by `~/.bashrc` through one line
   setup-user adds once (a `~/.bashrc` that is a link is left alone):
   - Up and Down run `history-search-backward` and `-forward`, in both key
     modes: with `nano` typed only earlier commands beginning with nano
     come back; with nothing typed they walk the whole history.
   - History: 50,000 commands, no duplicates, written as each command
     runs, so every terminal sees the others'. Tab completion ignores case
     and lists at once; Ctrl+R searches the history as a list when fzf is
     installed.
   - The prompt is one line with room above it: the parent folders in the
     theme's muted colour, the folder you are in bold, the git branch in
     turquoise inside a repository, how long a command took only past five
     seconds, the user and machine only over SSH, and a single mark in the
     accent colour that turns the danger colour, with the exit code, when
     a command fails. A long line puts the mark on a line of its own. The
     colours are read from the theme's `theme.json` at every prompt. The
     prompt starts no program (the branch is read from `.git/HEAD`) and
     reads its values as variables, so a folder's name is never run.
   - Every colour is the theme's: foot's sixteen colours, background, text
     and cursor come from the theme's generated `simurvan-theme.ini`, and
     when a theme is applied while a terminal is open, the next prompt sends
     the new values to it (OSC 4, 10, 11, 12), so open terminals change with
     the system, not only new ones.
   - The prompt sets the window title to the folder, says the folder with
     OSC 7 (a new foot window starts there) and marks itself with OSC 133
     (foot jumps between prompts).
4. `/usr/share/simurvan/foot/foot.ini` holds Simurvan's look; the person's
   `~/.config/foot/foot.ini` includes it, then the theme. JetBrains Mono
   with Vazirmatn for Persian, 18 by 14 padding, centred; a thin beam
   cursor that does not blink; no bell; no scrollback marks; 20,000 lines;
   the pointer hidden while typing. A `foot.ini` left exactly as earlier
   versions wrote it is replaced by the one that includes this; one the
   person changed is kept.

## Consequences

- The terminal follows the folder you are looking at, and its look follows
  updates and the theme without touching the person's files.
- Tests: `tests/terminal_test.sh` (new, in CI) types into a real bash in a
  pseudo-terminal (Up and Down, the prompt, a folder named like a command,
  the theme's colours, the history file), runs setup-user twice, and has
  foot check its file; the `here` unit tests; `tests/actions_test.sh`.
- Not checked: Files' window titles on a real session in every language
  (a translated Home title falls back to home, which is the same folder),
  foot older than 1.22 (the theme's `colors-dark` section needs it), real
  hardware.
