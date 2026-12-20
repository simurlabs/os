# ADR 0246: Every panel one family

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Builds on: ADR 0245 (the Simurvan shell's own look), ADR 0187 (the panels above the bar), ADR 0200 (how panels answer a person)
- Changes: every panel opens on the shell's surface instead of a framed card, and its window is made once and never unmapped; the shared parts (switch, buttons, rows, sliders, section names, tool tiles, chips, the calendar's days) move to the shell's one set of corners, type and motion. Amends ADR 0185 for what sits inside a panel: inner parts are softly rounded, the panel itself stays square.

## Context

After ADR 0245 the menu wore the shell's own look while the panels it
opens still wore the old one: a card framed in the active window border's
colour, square switches, capital section names with letter spacing,
numbers in a monospace face, bordered buttons. Saman (2026-12-20 01:58):
the Wi-Fi, Bluetooth and other panels must be one modern family with the
menu, pleasant to use and without bugs.

Each panel's window was also unmapped on every close, as the menu's was:
in the headless software preview each open of a panel threw its graphics
context away and kept about 25 MB that never came back (800 MB over 30
opens of Wi-Fi on main).

## Decision

1. **The surface.** `panels/Panel.qml` draws its page on `Surface`
   (ADR 0245): square, no line around it, one soft shadow. It opens from
   98% toward the bar and fades in, with render-thread animators only.
2. **Made once.** As the menu's (ADR 0245): closed, the window is clear,
   sits on the background layer under every window, takes no pointer and
   no keys; opening lifts it to the overlay layer and takes the keyboard.
   The page itself is still built only while open.
3. **One set of parts.**
   - the switch is a pill with a round knob that slides on the render
     thread;
   - buttons are filled and softly rounded, with no line around them,
     and dip when pressed;
   - section names are in sentence case with no letter spacing;
   - rows, chips, tool tiles and the calendar's days share
     `Theme.radiusSmall` and `Theme.radiusInner`; the theme's own control
     radius is left to the apps;
   - sliders have a rounded track and a round knob that follow the hand
     in the same frame;
   - numbers are in Inter with tabular figures, never a monospace face.
4. **Measured.** `tests/menu_perf_test.sh` gates the family's code rules
   on every pull request, and in CI's headless compositor opens the Wi-Fi
   panel 20 times: the time to its first frame against the stored
   software baseline (+15%) and its memory growth.

## Consequences

- The bar, its tray menu and the lock screen keep the old look until
  their own pull requests.
- A panel still builds its page on every open: the engine keeps part of
  each page it let go (about 2 MB an open of Wi-Fi in the headless
  preview, bounded by the test at 120 MiB over 20 opens). Keeping pages
  alive would need every page to stop its timers while hidden; that is
  left for later.
- Not checked: a GPU, a real screen, a real session or real hardware.

## Tests

- `tests/menu_perf_test.sh`: the panel's surface and its window, its
  animators, no monospace and no capitals in the family, no theme control
  radius, the switch, sentence-case section names, the Wi-Fi panel's open
  time and memory in CI.
- `tests/shell_hci_test.sh`: the panels wear no frame; the volume follows
  the hand. `tests/shell_calendar_test.sh`: the panel stays square with
  its new margins; the days share the shell's inner corner.
