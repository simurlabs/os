# 0188. The Simurvan menu: one key reaches everything

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): the launcher inside the shell, "Simurvan
  menu and the bar cover everything", fast.
- Amends `SUPER+Space` (KEYBINDINGS.md `palette.open`): the shell's menu
  first, fuzzel as the fallback.

## Context

SUPER+Space started fuzzel: a new process for each opening, apps only,
in fuzzel's own look. Panels and the session were reached by other keys
or the bar, never by typing.

## Decision

1. `shell/launcher/Launcher.qml`: a layer of the running shell
   (`simurvan-menu`, made on every screen, shown on the focused one), so
   opening it starts nothing. One field and one list: every app, every
   panel, Projects, and the session (lock, sleep, log out, restart, shut
   down; the last three open the power panel, which asks twice).
2. `shell/services/Menu.qml`: apps from Quickshell's own desktop entries
   (no process, no index to build); a search that ranks a match at the
   start, then at a word's start, then letters in order (`ff` finds
   Firefox), over the name and then the generic name, comment, keywords
   and categories; what you open is remembered (count and last use, in
   `~/.local/state/simurvan/menu.json`) and comes first.
3. Keys: type to find; Up/Down, Ctrl+J/K, Tab, PageUp/PageDown move;
   Enter opens; Esc or a click outside closes.
4. `keys.lua`: `SUPER+Space` calls the shell (`qs ... ipc call shell
   launcher`) and, when that fails (the shell is restarting or gone),
   runs the configured launcher, fuzzel. The bar's saffron square opens
   the menu too.

## Consequences

- fuzzel stays installed and themed: the fallback.
- Tests: `tests/shell_bar_test.sh` (the key with its fallback, the IPC
  call, the menu on every screen; fails on main).
