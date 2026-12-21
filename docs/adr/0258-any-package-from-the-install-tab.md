# ADR 0258: Any package of the repositories, from the menu's Install tab

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Builds on: ADR 0234 (Install, in the Simurvan menu), ADR 0222 and ADR 0223 (the base set every machine is held to), ADR 0245 (the shell's own look and its speed budget), ADR 0255 (every part of the menu by keyboard), the update's `--add` (its lock, snapshot pair, health check and undo)
- Changes: the Install tab of the menu (it is now the Install page), `simurvan apps` (new subcommands, `--package`)

## Context

Saman (2026-12-21 22:44), first of the menu's gaps: the Install tab
offered only the 41 apps of the list (ADR 0234). Anything else in the
repositories needed a terminal. He asked for it to be done in order,
much more modern and beautiful, the cleanest and most principled way,
fast on every machine, and every part complete.

## Decision

1. **What can be found.** Every package of the repositories pacman.conf
   enables: Arch's official repositories and Simurvan's own, on the
   machine's pinned snapshot. Not the AUR: building other people's
   recipes as root is a different trust decision, left for later (below).
2. **How it is found, fast.** `simurvan apps search WORD... --json`
   reads an index of the synced databases, never pacman, on a key. The
   index is `pacman -Si` read once into `~/.cache/simurvan/packages.tsv`
   with the synced databases' signature (each `.db` file's name, size and
   time of change) and a print of `/etc/pacman.conf` with the files it
   includes on its first line; any sync (`pacman -Sy`, an update), or a
   repository turned on, off or moved, changes the signature and the next
   search makes the index again. The
   shell warms it with `simurvan apps index` when the page opens.
   Installed packages are read from the local database's folder names, no
   file opened. A search is a few tens of milliseconds on a full
   repository set; the shell searches once the typing rests (100 ms) and
   only the newest words, and keeps the results on screen until the next
   ones arrive, so nothing waits on a key.
3. **Ranked for people.** Every word must be in the name or the
   description. Then: the name itself (`firefox`, or `firefox i18n` for
   `firefox-i18n-*`), names that start with the words, names that have
   them for graphical apps, other names, graphical apps whose
   description has them, the rest. Among equals a shorter name first,
   then pacman.conf's order of repositories. A package in two
   repositories is matched and shown only as the copy pacman takes (the
   first repository's), never by another copy's description. A package is a
   graphical app when it depends on a toolkit only graphical programs
   link (GTK, Qt, libadwaita, SDL, Electron, the menu entry helpers), not
   when it is a library, a language's module or documentation: inferred,
   since the databases carry no file lists; installed packages are known
   exactly from their `.desktop` files.
4. **The page.** The Install tab of the menu opens the Install page
   directly (its own search field has the keys). With no words, the
   sections as before, then **Installed by you**. With words, the list's
   apps that answer first, then **From the repositories**, each row with
   its repository, installed size or Installed, what it is, and one
   button. A row of the list's own app is not repeated among the
   repositories. Offline, the page says installing waits for the
   internet; with no synced database yet, that the package list comes
   with the first update; the list's apps work either way.
5. **Asked before, said plainly.** A package's Install or Remove first
   shows a sheet: where it comes from and its version; for an install,
   the packages that come with it (`pacman -Sp`), the download and the
   room on disk; for a removal, the packages only it used (`pacman -Rsp`)
   and what it frees; the names wrap in a part of the sheet that scrolls
   when they are many, by Up/Down, Page Up/Down, Home and End too (the
   keys stay in the sheet). When pacman cannot plan an install (a dependency
   in no repository, a damaged database), the sheet says pacman's own
   words and cannot go ahead. Enter goes ahead, Esc calls it off. The sheet says
   why it cannot go ahead when it cannot: offline, a pacman holding its
   lock ("another install or update is running"), or a refusal (below).
6. **Installing** is `pkexec simurvan apps add --package NAME`, through
   `simurvan update --add` like an app of the list: its lock, snapshot
   pair, health check and undo, on the current snapshot (`-S --needed`).
   Refused with nothing changed for a name in no enabled repository, one
   already installed, offline, or while pacman holds its lock.
7. **Removing** is `pkexec simurvan apps remove --package NAME`, under the
   update lock as `apps remove` (refused at once while an update,
   rollback or boot change runs or was left unfinished), `pacman -Rns`.
   Only what the person installed: never one of Simurvan's own (the base
   set, what Simurvan placed or has had of it, the machine's hardware
   packages from the hardware plan, `simurvan*`), never one that came
   with another package, never one another installed package needs and
   no other installed package that stays provides; each says why. Several
   packages are planned together (one `pacman -Rsp` for all), and when
   what would leave with them holds one of Simurvan's own, only the
   packages leave (`-Rn`). When pacman cannot plan the removal (a need
   it checks with versions, which the names alone do not show), it is
   refused with pacman's words before the password is asked.
8. **Installed by you** (`simurvan apps mine`): each installed app of the
   list once, by its name, then every package installed on purpose that
   is not Simurvan's own, graphical apps first.
9. **Progress and calling off.** The job's own lines show under the list
   with a moving line (a render-thread animator). While it only waits for
   the password it can be called off (pkexec stops, nothing ran); once
   the change has started it runs to its end, with the update's undo.
10. **Keys** (ADR 0255): typing anywhere on the page goes to its field;
    Down from the field reaches the first row's button, Up from it comes
    back; Up and Down move between rows, passing the section names;
    Enter or Space acts on the one chosen; Left and Right change the
    section while the field is empty; Esc clears the words, then goes
    back. In the sheet Enter goes ahead, Esc calls it off, Tab moves
    between its buttons. Right to left, everything mirrors.

## Consequences

- The menu reaches the whole repositories with the same snapshot and
  undo as the list's apps; nothing new can break the base set.
- Speed: the menu's budget is unchanged (`tests/menu_perf_test.sh` now
  also holds the Install page to render-thread animators, rows built as
  they come into view and reused, and a search that never runs on a key).
- The graphical-app mark in search results is an inference; a package
  without those dependencies that has a menu entry ranks as a program.

## Later decisions

- The AUR, or any recipe built on the machine: not offered. If ever, as
  its own decision with its own trust and review model.
- Flatpak and other app stores: not offered.

## Tests

- `simurvan-cli` unit tests (`repo::tests`) on a stand-in sync database:
  `pacman -Si` read whole with sizes and the app mark, ranking (the name,
  its start, apps, descriptions; every word; the limit), installed
  marking and one row per package across repositories, the index kept
  until a database changes, offline and a held lock said, Simurvan's own
  and needed packages refused, Installed by you, what an install brings
  and a removal frees, an install refused offline, while pacman runs and
  for unknown names, a removal under the lock.
- `tests/menu_keys_test.sh`: the page's search by real key presses.
- `tests/shell_install_test.sh`, `tests/menu_perf_test.sh`, the CLI
  rows test (`every_visible_command_has_a_row_in_cli_md`, now for
  `apps` too).

Not checked: a real session, real pacman on an installed system (a real
`pacman -Si` over the full repositories, `pkexec` and the password
dialog, a real install and removal), real network loss.
