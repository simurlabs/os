# ADR 0205: Keyboard and touchpad, one calm panel

- Status: proposed (2026-12-16)
- Builds on: ADR 0190 (Keyboard panel), ADR 0200 (how panels answer a person), ADR 0202 (panels framed like windows)

## Context

The Keyboard panel (ADR 0190) held layouts, the switch and two sliders, with
tinted rows, arrow buttons on every row and a ring round the chosen one. It
did not follow ADR 0200: nothing said what had changed, Delete removed a
layout at once, the keys at the foot never changed. The touchpad and mouse
had no panel at all: natural scrolling and tap to click could only be
changed in a file, which the shell's rules forbid.

## Decision

1. The answer first: the layout typing now as the one large line, and one
   quiet line under it naming the key that switches. What just changed is
   said there for 1.8 s ("✓ Added German", "✓ Moved"); an error in red.
2. Layouts are plain rows: the two letters the bar shows, the name, and a
   quiet word (Typing, At start). Alt+Up and Alt+Down move one; Delete
   twice within 3 s removes it (the row turns red, Esc cancels). After a
   move or a removal the keyboard stays on the layout.
3. The add field searches every layout the system knows; Up and Down choose
   among at most three visible results and, with none, move on through the
   panel. Nothing found says what to try.
4. Typing: Switch layouts with, Repeat (10 to 80 a second, by 5) and Wait
   (150 to 900 ms, by 50) are rows that step with Left and Right, kept once
   the steps stop.
5. Touchpad and mouse: Tap to click, Natural scrolling and Ignore while
   typing (shown only when a touchpad is there), the mouse wheel's natural
   scrolling, and Pointer speed (Slower −10 to Faster +10, Enter puts it
   back to Normal). Each says "✓ Kept" on its row.
6. `simurvan pointer get|set` reads Hyprland's options and whether a
   touchpad is there (a pointer named touchpad or trackpad), applies a
   change with `hyprctl eval`, and keeps it in its own block of
   `~/.config/simurvan/input.lua`, beside the keyboard's; every other line
   is kept.
7. Keys at the foot name what the chosen row's keys do. Colours are Theme
   tokens only.

## Consequences

- Everything the system's input layer sets for touchpad and mouse is
  reachable by keyboard in a native panel.
- Not verified on a real touchpad, mouse or Hyprland; previews used a
  stand-in for `simurvan keyboard` and `simurvan pointer`.
- Later: scroll speed, a left-handed mouse, per-device settings.

## Tests

`tests/shell_keyboard_test.sh` (21 checks, in CI), six more checks in
`tests/shell_hci_test.sh`, and unit tests in `pointer_panel.rs` (the rule,
speed range, what is not given stays, finding a touchpad, its own block).
