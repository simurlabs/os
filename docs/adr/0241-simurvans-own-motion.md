# ADR 0241: Simurvan's own motion

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0135 (no animations with `appearance.reduced_motion`), ADR 0074 (the desktop's cover and the shell's surfaces never animate)
- Changes: `hypr/look.lua` replaces the compositor's stock animations (and the one curve it set over them) with Simurvan's own set: four curves of its own and a timing for each part; the Lua config check validates curves and animations as Hyprland 0.57.2 does

## Context

Saman (2026-12-19): the desktop should have its own animations instead of
the compositor's stock ones. `look.lua` set one curve (`calm`) on four
parents (windows, fade, layers, workspaces), 200 ms each; every other leaf
(popups, the screen waking, a screen added, the border) still ran the
stock 800 ms on the stock curve, and windows left as slowly as they came.

## Decision

1. **Four curves, all named `simurvan-*`:**
   - `simurvan-glide` (0.16, 1) (0.3, 1): fast, then a long soft landing,
     no overshoot; things that arrive or move.
   - `simurvan-fold` (0.4, 0) (0.9, 0.6): a gentle start, then away;
     things that leave.
   - `simurvan-drift` (0.25, 0.8) (0.25, 1): a short drift that settles;
     workspaces.
   - `simurvan-even` (0.45, 0) (0.55, 1): symmetric; colour and dimming
     (focus, the border).
2. **Quick and calm.** `global` glides at 220 ms, so nothing falls back to
   the stock timing. A window pops in from 94 % (220 ms) and out to 96 %
   (140 ms); fades in at 180 ms and out at 120 ms; layers (menus and
   other apps' surfaces) fade only, 160 ms in and 100 ms out, since the
   shell's own panels move themselves; workspaces slide 12 % of the
   screen while fading (260 ms), the special workspace from below; the
   border's colour follows focus evenly (240 ms) and never spins.
   Leaving is always quicker than arriving; nothing is longer than 260 ms.
3. **Kept:** no animation at all with `appearance.reduced_motion`
   (`SIMURVAN_REDUCED_MOTION=1`, ADR 0135) and, since ADR 0242, on a
   machine that draws in software; the island, rail, wallpaper and cover
   layers never animate (`no_anim`).
4. **Checked as Hyprland checks it.** `tests/hypr_lua_check.py`'s mock
   now validates `hl.curve` (bezier, two points of two numbers in -1..2)
   and `hl.animation` (an existing leaf, speed above 0, a declared curve,
   a style the leaf takes), with the leaves and styles of Hyprland 0.57.2's
   own source, so a typo fails the test, not the session.

## Consequences

- A person's own `look.lua` can still set any curve or animation; theirs
  is read after this one.
- Not checked: how it looks and feels in a running session (no display
  here); only the config's validity and the timings.

## Tests

- `tests/hypr_lua_check.py`: only `simurvan-*` curves; the main leaves set;
  every timing at most 260 ms; leaving quicker than arriving; the border
  never spins; the old `calm` and the stock curve gone; the shell's
  surfaces `no_anim`; still none with reduced motion.
