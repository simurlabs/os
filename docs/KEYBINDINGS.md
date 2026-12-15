# Keybindings specification (v1)

`MOD` is the OS modifier, `Super` by default (`keybindings.modifier`).

## The grammar

The layout is a grammar, not a list, so it can be learned once:

| Prefix | Meaning |
|---|---|
| `MOD + key` | go to / open / toggle |
| `MOD + SHIFT + key` | move / send / the stronger variant |
| `MOD + CTRL + key` | system: session, power, displays |
| `MOD + ALT + key` | **reserved for the user**; Simurvan never binds it |

Rules:
1. No Simurvan binding uses `CTRL` or `ALT` without `MOD`, so app shortcuts
   are never stolen.
2. Directions are always `H J K L` (with arrow keys as aliases).
3. Every binding is an *action id*; users remap actions, not keys.
4. `MOD + /` always shows this sheet, filtered to the current context.

## Core

| Chord | Action id | Does |
|---|---|---|
| `MOD+Space` | `palette.open` | command palette |
| `MOD+/` | `help.keys` | keybinding sheet |
| `MOD+Return` | `terminal.open` | terminal (foot) |
| `MOD+E` | `files.open` | file manager (Nautilus) |
| `MOD+B` | `browser.open` | browser (Chromium) |
| `MOD+N` | `editor.open` | editor (Neovim in foot) |
| `MOD+Q` | `window.close` | close focused window |

The apps are one table, the `apps` section (ADR 0028): change one in
`~/.config/simurvan/apps.lua`, e.g. `simurvan.apps.browser = "firefox"`,
and its key follows. Your own keys go in `~/.config/simurvan/keys.lua`.

## Projects

| Chord | Action id | Does |
|---|---|---|
| `MOD+P` | `project.switch` | project switcher |
| `MOD+grave` | `project.previous` | back to previous project |
| `MOD+SHIFT+P` | `project.save` | save current session now |

## Window management

| Chord | Action id | Does |
|---|---|---|
| `MOD+H/J/K/L` | `window.focus.{left,down,up,right}` | move focus |
| `MOD+SHIFT+H/J/K/L` | `window.move.{left,down,up,right}` | move window |
| `MOD+F` | `window.fullscreen` | toggle fullscreen |
| `MOD+T` | `window.float` | toggle floating |
| `MOD+Tab` | `window.last` | last focused window |
| `MOD+1..9` | `workspace.go.N` | go to workspace |
| `MOD+SHIFT+1..9` | `workspace.send.N` | send window to workspace |

## Tools

| Chord | Action id | Does |
|---|---|---|
| `MOD+V` | `clipboard.history` | clipboard history (planned) |
| — | `notifications.center` | notification center (planned; its chord is chosen when it exists, `MOD+N` is the editor) |
| `MOD+M` | `focus.mode` | focus mode picker |
| `MOD+comma` | `settings.open` | settings |
| `MOD+SHIFT+S` | `screenshot.region` | screenshot a region |
| `MOD+SHIFT+R` | `screen.record` | toggle screen recording (planned) |

## System

| Chord | Action id | Does |
|---|---|---|
| `MOD+CTRL+L` | `session.lock` | lock (hyprlock at once, `bin/lock`; ADR 0132); also on the lock screen, where it starts a new lock screen when the old one died (ADR 0157) |
| `MOD+CTRL+Escape` | `session.power` | power menu |
| `MOD+CTRL+D` | `display.settings` | displays |

## Login screen

Before anyone is logged in no app runs, so these keys are the login
screen's own and are not action ids (ADR 0072). The person is already
chosen; only the password is typed. The people listed are the regular
accounts with a login shell in systemd's user database (`/etc/passwd`,
systemd-homed, LDAP or SSSD through NSS); when no one is listed, the field
first asks for a username.

| Key | Does |
|---|---|
| `Return` | log in |
| `Tab` | show the password, and hide it again |
| `Esc` | empty the field; while a password is being checked, give that login up (the field comes back empty, ADR 0162) |
| `Up` / `Down` | another person, on a machine with more than one (their name shows for a moment) |
| `Ctrl+U` | type a username (someone not listed); again, back to the list |
| `Ctrl+Alt+F2` | a text login |
