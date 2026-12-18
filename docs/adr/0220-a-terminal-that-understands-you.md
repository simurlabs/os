# ADR 0220: A terminal that understands you: folders by name, the package a program is in, a done notice

- Status: proposed (2026-12-17)
- Builds on: ADR 0219 (the terminal's shell, prompt and look)

## Context

Saman (2026-12-17) asked for the terminal to be smart, so a person's work
is easier: typing `downloads` with a small d and pressing Enter should go
to Downloads. With ADR 0219 the shell searched history by what was typed
and Tab ignored case, but a folder's name alone was "command not found",
a small typo in `cd` failed, a missing program said nothing about where
to get it, and a long command ended silently while you were in another
window.

## Decision

1. **A folder by its name.** Enter on a line that is only a name, when no
   command, alias, function or keyword has that name, goes to the folder
   it means. The folder is looked for in this order, and used only when it
   is the one match: the path itself; a folder here with that name in any
   case; one here that starts with it (three letters or more); the same in
   the home folder; one a typo away (a letter more, less, changed, or two
   swapped; names of four letters or more), here and then in home; and the
   folder of that name you go to most. `cd <name>` with a name that is no
   folder is looked up the same way. The line is rewritten to the `cd` it
   runs before it runs (`downloads` becomes `cd ~/Downloads`), so you see
   where you went and history keeps a plain `cd`. A name is letters
   (any script), digits and `. _ ~ + @ % : , / -`; a quote, `$`, a glob,
   `;`, `=` or a space leaves the line as typed, and a continuation line
   (inside a loop, a quote or a here-document) is never touched: PS2 marks
   it through a subscript that shows nothing.
2. **The folders you go to** are one line per visit in
   `~/.local/state/simurvan/folders`, written at the prompt when the
   folder changed (home and / are not written). The file keeps its newest
   2000 lines (trimmed when it passes 4000, when a terminal opens).
3. **A program that is not installed** says which package has it
   (`htop: not installed. Install it: sudo pacman -S htop`, or `It comes
   with <package>` when the names differ) from
   pkgfile, whose list `pkgfile-update.timer` refreshes daily (enabled by
   the installer and by `installer/install.sh`); with no answer it offers
   the installed command one typo away (`Did you mean grep?`). The exit
   code stays 127.
4. **cd and Tab fix small typos** (`shopt -s cdspell dirspell`).
5. **Shared history:** each prompt writes this terminal's commands and
   reads the other terminals' (`history -a`, `history -n`), so Up finds a
   command typed in another window.
6. **Ctrl+R** is a searchable list (fzf, now installed with Simurvan);
   bash-completion is installed for commands' options.
7. **A long command says it is done:** one that ran ten seconds or more
   sends a notification as it ends (OSC 777: "Done in 42s" or "Failed (2)
   after 42s", with the command), and foot shows it only when its window
   is not the one in front (`inhibit-when-focused=yes`).

## Consequences

- No program runs at the prompt or on Enter: the folder lookup is bash
  globs and string compares; pkgfile and the typo search run only after a
  command was not found.
- New packages: `bash-completion`, `fzf`, `pkgfile`.
- A folder and a command with the same name: the command wins. A file
  named like the folder is not a folder and is never gone to.
- Tests: `tests/terminal_test.sh` types into bash in a pseudo-terminal
  (fails on the ADR 0219 bashrc: 10 checks).
- Not verified on a real Simurvan session: foot's notification with
  mako, and pkgfile's first list before its timer first runs (until then
  the typo hint alone answers).
