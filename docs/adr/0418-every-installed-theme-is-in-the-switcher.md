# 0418. Every installed theme is in the switcher

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0398 (a theme is just a folder), ADR 0400 (the built-in themes are folders), ADR 0403 (the themes come from simurvan-themes), ADR 0404 (the Themes room is a row of cards)

## Context

Saman, 2027-01-01, on his machine: Everforest and every other installed
theme are missing from the Themes room. He asked for the root cause
fixed: one source of truth for the themes, shared by the CLI and the
shell, covering every place a theme is installed, followed at once with
no restart, and a test that fails when an installed theme is not listed.

The simurvan-themes package (ADR 0403) installs each of its themes
(catppuccin, catppuccin-latte, everforest, gruvbox, nord, rose-pine,
tokyo-night) as a folder in `/usr/share/simurvan/themes/<name>/`, beside
the built-in themes' own folders (ADR 0400). Nothing read that folder as
a list of themes. Each place that needed the themes made its own list
from two sources, a hard-coded list of the ten built-in names and the
folders in `~/.config/simurvan/themes/`:

- `theme_list::Cards::list` (`crates/simurvan-cli/src/theme_list.rs`),
  the list `simurvan theme list --json --watch` writes and the room
  follows: `appearance_panel::THEMES` plus `own_names_in(own_dir())`;
- `theme_list` and `all_theme_names` (`crates/simurvan-cli/src/main.rs`):
  `simurvan_theme::BUILTIN` and `THEMES` plus one's own;
- `simurvan_theme::resolve_in_with`, finding a theme by name: one's own
  folder, then the built-in themes compiled in; so `theme set everforest`
  and `appearance.theme = "everforest"` were an unknown theme too;
- `validate.rs` and the Appearance page's pictures, the same again.

ADR 0403 named the gap ("until then the package installs files nothing
lists"), expecting ADRs 0398 to 0400 to close it; those made the built-in
themes folders, but every list still started from the compiled-in names.

## Decision

1. **One source: `simurvan_theme::Roots`.** Every place a theme is: one's
   own folder (`own_dir()`: folders dropped in, `theme new`, `theme
   install`) and the installed themes' folder (`share_themes()`:
   `/usr/share/simurvan/themes`, or `SIMURVAN_SHARE_THEMES`), with the
   built-in themes embedded in the program. `Roots::names()` is every
   theme's name, each once, in the room's order: the built-in ones
   (`ROOM_ORDER`, moved here from the Appearance page), the installed
   ones, then one's own. `Roots::resolve()` finds one by name;
   `Roots::ships()` says whether the system ships it. The room's list,
   `theme list`, `theme check`, the Appearance page's pictures and
   `config check` all read it; nothing else lists themes. The shell keeps
   no list of its own: it follows `theme list --json --watch`. `config
   check` takes an installed theme, as one of one's own, only when it
   reads; reading another account's file (root under `sudo`) it takes one
   whose folder is there, nothing of it read, as for that account's own.
   `theme remove` says the installed theme of its name is back.
2. **An installed theme** is a theme folder in the installed themes'
   folder whose name a theme may have and is no built-in's (the built-in
   themes' own folders are there too and stay the built-in ones):
   `is_installed_in`, `installed_names_in`, `installed_in`, read as any
   theme folder is (`Theme::from_folder`).
3. **Found by name like a built-in.** One's own first, then the shipped
   theme (`shipped_in`: built in, else installed): `resolve_in` and
   `resolve_in_with` take the installed themes' folder beside one's own.
   One's own of an installed theme's name is worn over it, and it stands
   behind one's own that does not read, as a built-in does.
4. **The card.** An installed theme's card is no theme of one's own
   (`own` is whether one's own is worn over it); its stamp covers its
   installed folder as well as one's own of its name, so an update
   renders it again.
5. **Followed at once, cheaply.** The watcher watches every root of
   `Roots` to its depth with inotify, and, for each root and system.toml,
   the nearest folder above it that is there, for the next part of the
   way down: a root removed and made again, moved, or not made yet (the
   installed themes' folder before the first package makes it) is
   followed, each part as it is made; that folder above removed or moved
   away and another put in its place, the new one is watched. A theme added, installed, updated,
   renamed or removed is in the list, or gone, at once, with no restart.
   At idle it sleeps in the kernel: no timer, no polling.
6. **A theme that does not read never vanishes in silence, and never
   costs the room the others.** An installed theme that does not read is
   left out of the list and said by `simurvan theme list` (`warning:
   theme <name> is not offered: <why>`) and `theme check`; a built-in one
   that does not read is still a broken build. The room shows no text.
7. **Held by tests that fail when a theme is missing.**
   `every_installed_theme_that_reads_is_in_the_list` (the room's list
   equals `ROOM_ORDER`, the seven simurvan-themes names and one's own, and
   holds every installed theme that reads),
   `every_installed_theme_is_in_the_list_and_can_be_worn` (the CLI end to
   end), `a_theme_a_package_installs_is_in_the_list_at_once` (the watcher,
   its folder made after it started),
   `a_theme_one_builds_and_drops_in_is_in_the_list_at_once` (a folder of
   one's own made then filled, moved in, or dropped after
   ~/.config/simurvan/ is made again), `tests/installed.rs` (the lookup).

## Consequences

- Every installed theme is in the Themes room, and its pictures in the
  wallpaper changer when it is worn; each can be kept like any theme.
- A themes package installed or updated while the session runs shows at
  once; each installed theme is read again only when its folder changed.
- The watcher holds a few dozen more inotify watches (the installed
  folders, a few each).
- `simurvan theme list` now lists the built-in themes in the room's
  order, as the room does.
- Not checked here: the room on real hardware with the package installed
  (no Quickshell or display in CI's Rust jobs); the Rust tests stand in a
  folder of installed themes through `SIMURVAN_SHARE_THEMES`.
