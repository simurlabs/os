# 0202. Panels framed like windows

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Saman, 2026-12-16 18:41: give every panel a border like the windows'.

## Context

A focused window wears Hyprland's `active_border` (the theme's accent) at
`border_size` (the theme's `window_border`, 2 px by default, 1 to 3 from
Appearance's Border knob). The shell's panels wore only a 1 px hairline in
the theme's border colour, so they read as a different family.

## Decision

1. The theme's Quickshell file carries `shape.window_border`; the shell
   reads it as `Theme.windowBorder`. One knob (Appearance › Border) sets
   the frame of windows and panels together.
2. `Card` gains `frame`: a framed card wears `Theme.accent` at
   `Theme.windowBorder`. The bar's panels, the Simurvan menu and the tray
   menu are framed. Toasts, the rail and the bar keep their hairline.
3. Inside the frame no second ring: a Segmented choice shows keyboard
   focus by a quiet warm fill (`Theme.accentSoft`), as ADR 0200 rule 3
   asks. Buttons, toggles and the older list rows still draw a ring;
   they move to the fill as each panel is reworked.
4. Colours come only from theme tokens, so a later palette per panel that
   follows the theme (Saman, 18:42) needs no change here.

## Consequences

- Panels and windows read as one family; the frame follows the accent and
  the Border knob.
- Tests: `tests/shell_hci_test.sh` grows to 22 (6 new, failing before);
  `simurvan-theme` test `quickshell_carries_the_window_border_for_the_panels`.
- Previewed headless (Battery, Bluetooth, menu); not on real hardware.
