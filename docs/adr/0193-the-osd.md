# 0193. The OSD

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Item 1 of the completeness list Saman approved on 2026-12-16.

## Context

Volume, brightness, microphone and layout keys changed things with no
sign on screen; the bar's cells are calm now (ADR 0192) and show no
numbers at rest.

## Decision

1. One OSD window per screen (layer overlay, namespace `simurvan-osd`,
   no exclusive zone, an empty input mask: it never takes a click).
2. It follows the values, not the keys: the default sink's volume and
   mute, the default source's mute, `Status.brightness`, and
   `Keyboard.currentShort` (two or more layouts). Whatever changed them
   (a key, a panel, a script, another app), the card shows.
3. Only on the screen in use (Hyprland's focused monitor), 56 px off the
   bar's edge, on the bar's side (ADR 0191), for 1.4 s from the last
   change. Nothing for the first 2 s, while values arrive at start.
4. The card: 320 x 64, square, the panel surface and border; the icon in
   saffron (danger red when muted), the name, the value in mono, and a
   2 px saffron level line that slides to the new value. It rises 6 px
   from the bar's side as it fades in; reduced motion: no movement.
5. `qs ipc call shell brightness <percent>` sets brightness.

## Consequences

- No extra process: the values are already watched by the shell.
- Tests: `tests/shell_bar_test.sh` (fails on main). Preview:
  `docs/design/shab/osd-brightness.png`.
