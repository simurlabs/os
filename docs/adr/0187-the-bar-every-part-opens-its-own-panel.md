# 0187. The bar: every part opens its own panel, every panel has a key

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): redesign the bar so each part (Wi-Fi, for
  one) opens its own panel; a simple, fast key for each; brightness in the
  bar; a system tray; a Monitors panel (ADR 0189); write SUPER, never MOD;
  never send anyone to a config file or code.
- Replaces DESIGN.md's Context Island (signature element 3) and amends
  ADR 0028's `bar` section (a `height` key).

## Context

The island was one floating pill. Its status part (sound, Wi-Fi, battery,
do not disturb) was a single button that opened quick settings, a list of
everything; reaching Wi-Fi took a click and then a choice. Battery and the
session shared one panel. There was no calendar, no tray, no brightness at
a glance, and SUPER+/ opened the keys as a text file in a terminal.

## Decision

1. **The bar** (`shell/bar/Bar.qml`, replacing `Island.qml`): one square
   strip along the bottom edge, 40 px (`bar.height`), the theme's surface
   under one hairline. Left: the menu's saffron square (ADR 0188), the
   workspaces as numbered squares (the one in use filled saffron, used
   ones outlined), the project with its branch and changed files (the
   switcher), the focus timer while it runs. Middle: the time and date
   (the calendar). Right: the tray, brightness, do not disturb (while
   on), sound, Bluetooth, Wi-Fi, battery, quick settings, power. Each is a
   `BarCell`: square, full height, lit with a 2 px saffron line on the
   side its panel opens. Its layer keeps the name `simurvan-island` and
   its handoff step `island` (shell-watch, the cover: ADR 0036, 0074).
2. **One panel per part**, opened right above its cell (the cell tells
   `Ui` where its middle is per screen, so a key opens it there too), and
   closed by its key, Esc, or a click outside: Wi-Fi, Bluetooth, Sound,
   Display, Monitors (ADR 0189), Battery (new: the level as a number and
   ten cells, time left, the power profile), Calendar (new: the month in
   square cells with the Gregorian day large and the Solar Hijri day in
   the corner, Saturday-first where the Persian date is on), Quick
   settings, Power (now the session only, with L S O R P; log out,
   restart and shut down still asked twice), Keys. Each panel's header
   shows its mark and its key as keycaps.
3. **Keys** (`hypr/keys.lua`): SUPER+CTRL+W Wi-Fi, B Bluetooth, A sound,
   D display, M monitors, P battery, C calendar, N new project, Escape
   power, L lock;
   SUPER+, quick settings; SUPER+/ the keys panel. The keys the shell
   shows are one list, `services/Shortcuts.qml`; a test holds it to
   `keys.lua` both ways.
4. **The tray** (`bar/Tray.qml`, `TrayMenu.qml`): Quickshell's
   StatusNotifier items as squares; click runs the app's action, middle
   click its second one, right click (or an app that only has a menu)
   opens its menu drawn by the shell, square, with submenus in place.
   Loaded 1.5 s after the bar, as Bluetooth's cell is: neither may hold
   the shell's first frame on a D-Bus service that is not up (as power
   profiles once did, ADR 0036).
5. **Brightness** in the bar on a machine with a backlight: the level,
   the wheel changes it by 5, a click opens Display.
6. **SUPER, never MOD**, in the shell, `keys.lua`, the skel files and
   `KEYBINDINGS.md`.
7. **No file, no terminal**: the keys are a panel (searchable), not
   `less` in foot. Every setting the bar reaches is a panel. Two that
   sent people elsewhere now have their own:
   - **Wi-Fi at work or school** (802.1X): the Wi-Fi page asks for the
     user name, the password, the method (PEAP with MSCHAPv2, or TTLS
     with PAP) and, optionally, the server's domain, which makes its
     certificate checked against the system's authorities; without it the
     page says the certificate is not checked. `simurvan wifi connect
     --identity --eap --domain` (password on stdin, then through a 0600
     file, as for any password); it no longer answers "set it up with
     nmtui".
   - **New project** (SUPER+CTRL+N, the rail's +, the menu): the git
     folders in your home are offered, any folder can be typed, the name
     is made from it; `simurvan project add` appends one `[[project]]`
     block after checking the whole file and keeps every other line. The
     rail's + used to open `system.toml` in an editor in a terminal.

## Consequences

- The quick settings panel stays, as the overview; nothing it did is
  gone.
- Tests: `enterprise_is_joined_with_a_user_name_and_a_private_password`,
  `enterprise_sign_in_is_checked_before_anything_runs`,
  `a_password_network_is_not_joined_as_enterprise` (simurvan-status),
  `project_add_tests` (simurvan-cli), the enterprise argument lists in
  `tests/shell_logic_test.sh`; `tests/shell_bar_test.sh` (each panel has its page and its key,
  each cell opens a panel that exists, shown keys are bound keys, no
  MOD, SUPER+/ is the panel; fails on main), `tests/shell_logic_test.sh`
  (the bar's cells are named for a screen reader), `tests/first_frame_test.sh`,
  `tests/pixel_checks_test.sh`. Real frames of every panel are in the PR.
