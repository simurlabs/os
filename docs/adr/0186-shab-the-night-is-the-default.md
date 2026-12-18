# 0186. Shab: the login's night is the desktop's default

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): make the desktop more beautiful than any
  other, starting from the proposal "Shab" (night) he went ahead with.
- Amends `appearance.theme`'s default (ADR 0064): `chini` becomes `shab`.
  Chini and Lajvard stay, chosen in `system.toml` as before.
- Amended by ADR 0231: the default is now `sunset`; Shab stays a theme.

## Context

Boot, the login screen and the cover are the Zafaran night (#1A1D24,
saffron #D9B66C, gilt #F0D79C, parchment, ember). The desktop then turned
to Chini, a light porcelain theme: the one step of the day where the
whole screen changed colour at once, from night to white.

## Decision

1. A built-in theme `shab` (`themes/shab.toml`), dark: base #14171D,
   surface #1A1D24 (the compositor's night, so a frame before the shell
   is the same colour as its bar), raised #222630, hairlines #323745,
   parchment text #ECE6D8, saffron accent #D9B66C, sunrise #5FC4B8, clay
   #EC9A79 for what cannot be undone; square (ADR 0185). It passes the
   same WCAG AA checks as every built-in theme, the terminal colours
   included (`simurvan theme check`).
2. It is the default: `appearance.theme = "shab"` in a new `system.toml`
   (`simurvan config init`, the example file), and the shell's fallback
   theme file is `/usr/share/simurvan/themes/shab.json`.
3. A `system.toml` that names a theme keeps it. Machines already
   installed keep the theme they have.

## Consequences

- From the firmware's logo to the desktop the screen stays in one night.
- The ISO E2E's desktop judge (`tests/e2e/check_desktop.py`) knows the
  Shab bar (ADR 0187) as well as Chini's island, whose real frames stay
  fixtures. New fixtures `desktop-shab-bar.png` (1280x800) and
  `desktop-shab-bar-1024.png` are real frames of the shell drawn by
  Quickshell 0.3.2 under sway's headless backend.
- Tests: `every_builtin_theme_parses_and_passes_accessibility` (with
  shab), `tests/theme_login_test.sh` and `tests/cli.rs` (the default is
  shab; fail on main), `tests/pixel_checks_test.sh`.
