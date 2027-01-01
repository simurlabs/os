# Keybindings specification (v1)

`SUPER` is the OS key (the one with the logo, beside Alt). Simurvan writes it SUPER everywhere you see a key (ADR 0187); on the shell's keycaps it is a diamond, always first, then Ctrl, Alt, Shift and the key (ADR 0229).

## The grammar

The layout is a grammar, not a list, so it can be learned once:

| Prefix | Meaning |
|---|---|
| `SUPER + key` | go to / open / toggle |
| `SUPER + SHIFT + key` | move / send / the stronger variant |
| `SUPER + CTRL + key` | system: session, power, displays |
| `SUPER + ALT + key` | **reserved for the user**; Simurvan never binds it |

Rules:
1. No Simurvan binding uses `CTRL` or `ALT` without `SUPER`, so app shortcuts
   are never stolen.
2. Directions are always `H J K L` (with arrow keys as aliases).
3. Every binding is an *action id*; users remap actions, not keys.
4. `SUPER + /` always shows this sheet, filtered to the current context.

## Core

| Chord | Action id | Does |
|---|---|---|
| `SUPER+Space` | `palette.open` | the Simurvan menu: apps, every panel, the session (ADR 0188; fuzzel when the shell is not running); its own keys are under Inside the menu |
| `SUPER+/` | `help.keys` | the keys panel: the keys used most first, groups 1–5 (0 all; 5 is the keys inside the menu), find a key by a word or by pressing it (Ctrl+W asks about SUPER+Ctrl+W; Tab, then a key), Enter runs it (ADR 0187, 0229) |
| `SUPER+Return` | `terminal.open` | the terminal chosen in Default apps (foot until you choose), in the folder of the window in front: the folder Files shows, or the one the terminal is in; else home |
| `SUPER+E` | `files.open` | the file manager chosen in Default apps (Nautilus), on the folder of the window in front (the terminal's folder); else home |
| `SUPER+B` | `browser.open` | the web browser chosen in Default apps (Chromium) |
| `SUPER+N` | `editor.open` | the text editor chosen in Default apps (Neovim, in the terminal) |
| `SUPER+Q` | `window.close` | close focused window |

These four keys open the apps chosen in Default apps (the menu's
Settings, or `simurvan defaults set`, ADR 0259), the same ones files and
links open in. To have a key run something else, set it in the `apps`
section, `~/.config/simurvan/apps.lua`, e.g. `simurvan.apps.browser =
"firefox"`; that line wins for the key only. Your own keys go in `~/.config/simurvan/keys.lua`.

## Projects

| Chord | Action id | Does |
|---|---|---|
| `SUPER+P` | `project.switch` | project switcher |
| `SUPER+CTRL+N` | `project.new` | New project panel: pick a git folder in your home or type one, name it, Enter |
| `SUPER+grave` | `project.previous` | back to previous project |
| `SUPER+SHIFT+P` | `project.save` | save current session now |

## Window management

| Chord | Action id | Does |
|---|---|---|
| `SUPER+H/J/K/L` | `window.focus.{left,down,up,right}` | move focus |
| `SUPER+SHIFT+H/J/K/L` | `window.move.{left,down,up,right}` | move window |
| `SUPER+F` | `window.fullscreen` | toggle fullscreen |
| `SUPER+T` | `window.float` | toggle floating |
| `SUPER+Tab` | `window.last` | last focused window |
| `SUPER+Y` | `window:layouts` | switch this workspace's layout (ADR 0370): the next one lit, Y or the arrows move the light, let go of SUPER (or Enter) to apply, Esc cancels |
| `SUPER+SHIFT+Y` | `window:layoutsback` | the same, the layout before lit |
| `SUPER+[` | `window:narrower` | narrower: Tile the window, Main the main window's share, Scroll the column; Stack the window before |
| `SUPER+]` | `window:wider` | wider (Stack: the window after) |
| `SUPER+1..9` | `workspace.go.N` | go to workspace |
| `SUPER+SHIFT+1..9` | `workspace.send.N` | send window to workspace |

## Tools

| Chord | Action id | Does |
|---|---|---|
| `SUPER+V` | `menu:clipboard` | the Clipboard picker (Tab to Emoji and Symbols, ADR 0342): what you copied, newest first; Enter pastes it into the window in front (ADR 0329) |
| `SUPER+.` | `menu:emoji` | the Emoji picker (Tab to Symbols, ADR 0342): every emoji, found by its name in English and in your keyboards' languages; Enter types it into the window in front (ADR 0330) |
| — | `notifications.center` | notification center (planned; its chord is chosen when it exists, `SUPER+N` is the editor) |
| `SUPER+M` | `focus.mode` | focus mode picker |
| `SUPER+X` | `bar.mode` | bar mode: every bar cell shows its letter; press it to run it, 1-9 a workspace, Space the menu, Esc leaves |
| `SUPER+SHIFT+T` | `themes.room` | the Themes room: ←→ (H L), or the pointer moved over a card, tries each theme on the whole shell, typing finds one by its name, Enter keeps it, Esc clears what was typed, then puts yours back (ADR 0251, 0404, 0419) |
| `SUPER+CTRL+Space` | `shell:wallpapers` | the wallpaper changer, the same row of cards for pictures: the theme's own pictures, then yours (Pictures/Wallpapers, then Pictures); ←→ (H L), or the pointer moved over a card, choose a picture (the desktop stays as it is), typing finds one by its name, Enter sets it (or a click on a picture), Esc clears what was typed, then closes with nothing changed (ADR 0405, ADR 0416, ADR 0419) |
| `SUPER+SHIFT+S` | `screenshot.region` | screenshot a region |
| `SUPER+SHIFT+R` | `screen.record` | toggle screen recording (planned) |

## System

| Chord | Action id | Does |
|---|---|---|
| `SUPER+CTRL+L` | `session.lock` | lock (hyprlock at once, `bin/lock`; ADR 0132); also on the lock screen, where it starts a new lock screen when the old one died (ADR 0157) |
| `SUPER+CTRL+Escape` | `session.power` | power panel; then L lock, S sleep, H hibernate (only where the machine can), O log out, R restart, F restart into the firmware setup (UEFI only), P shut down (log out, restart, firmware setup and shut down asked twice) |
| `SUPER+CTRL+W` | `panel.wifi` | Wi-Fi panel |
| `SUPER+CTRL+B` | `panel.bluetooth` | Bluetooth panel |
| `SUPER+CTRL+A` | `panel.sound` | sound panel |
| `SUPER+CTRL+D` | `display.settings` | display panel: brightness, night light |
| `SUPER+CTRL+P` | `panel.battery` | battery panel: level, time left, power profile |
| `SUPER+CTRL+C` | `panel.calendar` | calendar panel: the month in both calendars |
| `SUPER+CTRL+U` | `panel.media` | media panel: what is playing, cover, position; Space plays or pauses, ←→ back and on |
| `SUPER+CTRL+I` | `panel.notifications` | notification centre: every notification by app, do not disturb, quiet hours; Enter opens, Delete closes |
| `SUPER+CTRL+K` | `panel.keyboard` | keyboard panel: add any layout (search in English or Persian), order, switch key, repeat |
| `SUPER+CTRL+O` | `panel.about` | About: the system, its version and this computer; C copies it all, D runs the health check |
| `SUPER+CTRL+T` | `panel.time` | Time zone: type a city, Enter sets it; Ctrl+N sets the time from the network |
| `SUPER+CTRL+F` | `panel.firmware` | Firmware: each device's firmware version, updates from its maker once turned on, and why one cannot be applied (ADR 0221) |
| `SUPER+CTRL+G` | `panel.updates` | updates panel: up to date or how many wait, Update now (U), Check again (R), the packages, earlier systems to roll back to (Enter twice) |

Each panel opens over the bar's cell for it, and its key shows in its
header. The same key closes it; Esc closes it too (ADR 0187).

## Inside the menu

Once the menu is open (`SUPER+Space`), these are its own keys and are
not action ids (ADR 0255). Typing goes to the search from anywhere in
the menu. The list is the menu's own (`MenuText.keys`): the keys panel
(`SUPER+/`) shows it as its group Menu (chip 5), and a test fails
when the menu answers a key that is not here.

| Key | Does |
|---|---|
| `Tab` | Next place: search, rows, tabs |
| `Shift+Tab` | The place before |
| `Ctrl+Tab` | Next tab, from a page too |
| `Ctrl+Shift+Tab` | The tab before |
| `←↑↓→` | Move, the way it is drawn |
| `Ctrl+J` | Next tile or row |
| `Ctrl+K` | Tile or row before |
| `Page Down` | Eight rows down |
| `Page Up` | Eight rows up |
| `Home` | In the tabs, the first |
| `End` | In the tabs, the last |
| `Enter` | Open the one chosen |
| `Space` | Open; on the Sound tile, mute |
| `←→` | Sound tile: the volume |
| `←→` | A setting found: move it |
| `Enter` | A switch found: on or off |
| `Shift+Enter` | A setting found: its panel |
| `Enter` | A setting typed, as brightness 40: do it |
| `Alt+1–6` | An app used most |
| `Ctrl+1–4` | A tab of the strip |
| `Backspace` | Erase; with no words, back one level |
| `Esc` | Close the menu, from any page |
| `Tab` | Pickers: the next picker |
| `Shift+Tab` | Pickers: the picker before |
| `Enter` | Symbols: type the one chosen |
| `Shift+Enter` | Symbols: copy the one chosen |
| `←→` | Install: section before, after |
| `Space` | Install: add or remove the one chosen |
| `Enter` | Install: in its sheet, go ahead |
| `Enter` | Default apps: a kind's apps, then use one |
| `J` | Keyboard, Default apps: the next row, as ↓ |
| `K` | Keyboard, Default apps: the row before, as ↑ |
| `Delete` | Keyboard: remove, press twice |
| `Alt+↑↓` | Keyboard: move a layout |
| `Enter` | Clipboard: paste into the window in front |
| `Shift+Enter` | Clipboard: copy only |
| `Alt+Enter` | Clipboard: open a link, a picture, a file |
| `Ctrl+P` | Clipboard: pin or unpin |
| `Ctrl+H` | Clipboard: show a key |
| `Delete` | Clipboard: forget the one chosen |
| `Shift+Delete` | Clipboard: forget all but the pins, press twice |
| `Alt+1–9` | Clipboard: paste a pin |
| `Enter` | Emoji: type it into the window in front |
| `Shift+Enter` | Emoji: copy it |
| `Ctrl+←→` | Emoji: group before, after |
| `Ctrl+1–6` | Emoji: skin tone |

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
