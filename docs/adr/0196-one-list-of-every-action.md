# 0196. One list of every action

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Step 1 of the shell architecture Saman approved on 2026-12-16 (one
  source for every action, then one schema for every setting, modules, one
  backend contract, lazy surfaces with budgets, render tests).

## Context

One action of the desktop was written down in up to four places: the
Simurvan menu's entries (services/Menu.qml), the keys Hyprland binds
(hypr/keys.lua), the key chips and the Keys panel (services/Shortcuts.qml),
and the menu groups (Menu.qml again, by id prefix). A test held two of
them to each other by reading literal lines. A key could exist that the
Keys panel never showed (SUPER+Tab, the mouse, the hardware keys), and
adding an action meant editing three files.

## Decision

1. `/usr/share/simurvan/actions.json` (in the checkout
   `system/usr/share/simurvan/actions.json`) lists every action once: id,
   title, words the menu matches, icon, menu group, the key as shown, the
   chord Hyprland binds, what it does (`shell:` a call the shell answers,
   `app:` or `open:` an app of the apps layer, `hl:` a window action,
   `exec:` a command), whether it works on the lock screen, its Keys panel
   group, and the fallback when the shell is not running. Keys bound in a
   loop (focus, move, workspaces, the mouse, hardware keys) are listed once
   each as a family. It also holds the menu's groups and the Keys panel's
   groups.
2. Hyprland binds every action's key from it (keys.lua, through
   hypr/json.lua, a small strict reader: broken JSON is an error, never a
   guess). If the file cannot be read, keys.lua binds the terminal, the
   menu (fuzzel as its fallback) and close, and says why, so a desktop
   never has no keys.
3. The shell reads it once at start (services/Actions.qml): the menu's
   entries and groups, the key chips on the bar and in panel headers, and
   the Keys panel all come from it. The Keys panel now shows every key the
   desktop binds, the families included.
4. The selected row in the menu shows its own key, so the menu teaches the
   key that skips it next time.
5. `tests/actions_test.sh` holds the rules: unique ids, no chord bound
   twice or over a family's key, SUPER+ALT left to the person, every key
   shown is the chord bound, every action reached from the keyboard (a key
   or the menu), everything it does exists, every menu entry opens and has
   an icon, English titles, nothing binds an action outside the list, and
   the Lua reader reads the file exactly as Python does.

## Consequences

- Adding an action is one entry; the menu, the key, the chip and the Keys
  panel follow, and the test refuses a clash.
- Same 74 binds as before (tests/hypr_lua_check.py).
- Menu open, headless, 11 runs: 170 ms median to the first frame, in the
  135 to 170 ms range measured before this change. Not measured on real
  hardware.
- Tests: `tests/actions_test.sh` (fails on main: 1 of 23 pass);
  `tests/shell_bar_test.sh`, `tests/shell_notifications_test.sh` and
  `tests/shell_appearance_test.sh` now read the keys from actions.json.
