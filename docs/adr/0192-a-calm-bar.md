# 0192. A calm bar

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): the bar is crowded; it should be minimal
  and clean, and the open cell should be marked by a thin line, better
  than a plain underline.
- Amends ADR 0190 (switches always on the bar).

## Decision

1. At rest the bar shows the menu mark, workspace numbers, the clock and
   date, the keyboard layout (two or more), network, sound, battery and
   power. Numbers beside icons (volume, network name, brightness) are
   left to the tips and panels; the battery's percent shows when low or
   charging.
2. A switch shows only while it is on: do not disturb, night light, keep
   awake, the microphone while muted or listened to, a recording while it
   runs. What is playing shows while it plays.
3. Bar mode (SUPER+X) unfolds every cell (project, window, app icons on
   workspaces, tools, brightness, every switch) with its letter, so
   nothing is out of reach of the keys.
4. The cell whose panel is open gets a 2 px saffron thread on the
   panel's side that grows from the middle of the cell outwards with a
   slight overshoot, and a soft glow fading into the cell. Reduced
   motion: it appears at once.

5. The Display panel (SUPER+CTRL+D) holds brightness, night light and
   each screen's resolution, refresh rate and scale (tried for 15 s, as
   in ADR 0189). The separate Monitors panel and SUPER+CTRL+M are gone.

## Consequences

- Fewer cells at rest; the same reach by keys and the menu.
- Tests: `tests/shell_bar_test.sh` (fails on main).
