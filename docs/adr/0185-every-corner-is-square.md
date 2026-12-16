# 0185. Every corner is square; windows carry a 2 px border

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): "rounding = 0 as the default for window
  borders, and border = 2 as the default"; then "everything must be
  rounding 0, corners 0; the launcher too".
- Amends the shape of every built-in theme (`themes/*.toml`) and the
  Hyprland render of `crates/simurvan-theme`.

## Context

The shell drew its surfaces with `radius_window` 14 and its controls with
`radius_control` 10, and Hyprland rounded application windows with the
same `radius_window`, under a 1 px border (`border_width`). One number
drove both the shell and every window, so neither could change alone.

The shell also could not be square even when a theme asked: `Theme.qml`
read `radius_window || 14` and `radius_control || 10`, and JavaScript's
`||` takes 0 for "missing". A theme with 0 drew 14 and 10. Controls had
their own literal corners besides (the island's pills 22, the toggle 12
and 9, the slider 3, 8 and 12, the key caps 5, the back arrow 8), which no
theme reached.

## Decision

1. Every built-in theme's `radius_window` and `radius_control` is 0. The
   shell's surfaces (the bar, panels, the menu, cards, fields, buttons,
   toggles, sliders, key caps) are square.
2. Application windows have their own two knobs in `[shape]`:
   `window_rounding` (Hyprland `decoration.rounding`) and `window_border`
   (Hyprland `general.border_size`), 0 and 2 when a theme names neither
   (`DEFAULT_WINDOW_ROUNDING`, `DEFAULT_WINDOW_BORDER`). A theme file from
   before still parses. They are the settings the menu's Appearance
   section will offer later; the shell's own `border_width` (its
   hairlines) stays 1.
3. `Theme.qml` reads the shape with `??`: 0 is square, and a theme with no
   shape is square too.
4. No corner in the shell's QML is a number: every `radius` is the
   theme's (`Theme.radiusControl`, `Theme.radiusWindow`), except the
   drawings of a battery and a light, which are pictures. The focus ring
   of a square control is square (no +4 around 0).
5. A square card's shadow is one dark slab straight below it; the stepped
   rings that suit a rounded card read as a frame around a square one.

## Consequences

- A theme can still round the shell, or the windows, by itself; the two
  no longer move together.
- Tests: `windows_are_square_with_a_two_pixel_border_by_default` and
  `window_knobs_are_their_own` (`crates/simurvan-theme`, the first fails
  on main: Hyprland got `rounding = 14` and `border_size = 1`);
  `tests/shell_bar_test.sh` (no numeric radius in the shell; `??` in
  `Theme.qml`; fails on main).
