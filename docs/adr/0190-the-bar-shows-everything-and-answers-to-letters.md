# 0190. The bar shows everything and answers to letters

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): "the bar is still very incomplete";
  everything must be seen on the bar, not hidden behind a panel;
  everything keyboard first; a better idea than switches that appear only
  while the pointer is over the bar; any keyboard layout can be added from
  the menu; Quick settings must not repeat what the bar already shows.
- Builds on ADR 0187 (one panel per part) and ADR 0188 (the menu).

## Context

After 0187 the bar opened a panel per part, but Do not disturb showed
only while on, night light and the screenshot hid in Quick settings, the
window in use and what is playing were nowhere, and a second keyboard
layout could only be added by editing a file. Quick settings repeated
Wi-Fi, Bluetooth, brightness and the battery, all on the bar already. A
bar that reveals its switches only under the pointer cannot be used from
the keyboard and hides its state the rest of the time.

## Decision

1. **Every switch is always on the bar**, dim when off and saffron when
   on: Do not disturb, Night light, Keep awake (an idle inhibitor held by
   the shell, which hypridle honours), the microphone (muted is red; lit
   while an app is listening). Then the tools: Screenshot of an area
   (saved to ~/Pictures/Screenshots and copied) and Record an area
   (wf-recorder when installed: red with its time while recording, a
   second press stops and keeps it in ~/Videos).
2. **Bar mode, SUPER+X**: the bar on the screen in use takes the
   keyboard and every cell shows its letter beside it: O project, T focus
   timer, C calendar, M media, Z do not disturb, L night light, E keep
   awake, V microphone, S screenshot, R record, K next layout (Shift+K
   the Keyboard panel), D display, A sound, B Bluetooth, W Wi-Fi,
   P battery, Q power. 1-9 go to a workspace, Space opens the menu, the
   arrows and Enter walk the cells, Esc leaves. A switch keeps the mode
   on, so several can be flipped in a row; a panel ends it. A strip over
   the clock says the keys while it is on.
3. **Quick settings is gone**: nothing it held is missing from the bar,
   and SUPER+, no longer opens it. Every switch is also in the menu.
4. **The window in use**: its app's icon and its title after the
   project. **Workspaces** show the icons of up to three apps on each.
5. **Media**: what is playing (any MPRIS player) with play or pause and
   its title; a middle click plays or pauses; a click opens the Media
   panel (cover, title, artist, album, where it is, seek, back, play, on;
   a choice of player when there are several). SUPER+CTRL+U.
6. **Keyboard**: with two layouts or more, the bar shows the one typing
   (FA, EN, AR, DE); a click types with the next, a right click opens the
   Keyboard panel (SUPER+CTRL+K, and in the menu). The panel adds any of
   the system's layouts and variants (`base.lst`, about 590), searched in
   English, by code or by its Persian name ("فارسی", "عربی"); orders them
   (Alt+arrows), removes one (Del), chooses the switch key and the
   repeat. `simurvan keyboard set` checks each against the system's list
   (at most four, no duplicates, a switch when there are two), applies it
   with `hyprctl eval` and keeps it in a block of
   `~/.config/simurvan/input.lua` that is the panel's alone; other xkb
   options are kept.
7. **Every cell says what it is** on hover after a moment, with its key.

## Consequences

- No state of the machine is hidden: what is on is lit on the bar.
- Everything on the bar works from the keyboard without the pointer.
- wf-recorder is not in the image yet: until it is (a package decision
  for Saman), the record cell shows only where it is installed.
- Tests: `keyboard_panel` tests (simurvan-cli: the list read, only
  toggling switches, options kept, unknown layouts refused, the block
  replaced); `tests/shell_bar_test.sh` (unique letters, each switch on
  the bar, no Quick settings, SUPER+X, layouts added through simurvan);
  `tests/shell_logic_test.sh` (IconButton named).
