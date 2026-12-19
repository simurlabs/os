# ADR 0245: The Simurvan shell's own look

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Builds on: ADR 0188 (the Simurvan menu), ADR 0195 (pages inside the menu), ADR 0217 (its words, sums and sections), ADR 0241 (Simurvan's own motion)
- Changes: the menu becomes one square card with a strip of tabs, a greeting, a pill search field, the apps used most and live tiles; the shell gets one kit of parts (surface, tab, app tile, live tile, slider) and one set of shape, type and motion tokens; the search runs over an index built when the list changes; `tests/menu_perf_test.sh` gates the menu's speed. Later pull requests move every panel, then the bar and the lock screen, onto the same kit.

## Context

Saman showed the bar and the menu to people who know other desktops on
the same compositor: at a glance they took ours for another project's.
An audit (2026-12-20) found why:

1. one card centred over a full-screen dark scrim, framed in the active
   window border's colour;
2. hard corners with a hard drop shadow straight down;
3. search over a list of groups, each row an icon, a name and a chevron,
   walked with Enter and Back;
4. section names, counts and hints in capitals and in a monospace face,
   the strongest cue of all;
5. a bar of logo, numbered workspaces, a monospace clock in the middle and
   icons at the end;
6. a generic fade-and-rise, a flat card with a border.

It also found work done on every frame: the reveal animated a plain
property several bindings read, so the GUI thread re-evaluated them each
frame; the card animated its height and width, so its column was laid
out again on every frame; the search lowered and scanned every title on
every key.

Saman's decision (2026-12-20 01:50 to 02:32): the concept "Wing",
simplified and centred, with the window's corners at zero; one family for
every panel; clean, fast, no lag, and better than the concept picture.

## Decision

1. **One surface.** `components/Surface.qml`: opaque, square at its outer
   corners on every theme (`Theme.radiusOuter` is 0), no line around it,
   standing off the desktop by one soft, wide shadow: a pre-blurred
   picture (`components/art/shadow.png`, 5 KB) drawn as nine pieces by a
   `BorderImage`, the cost of a rectangle on every renderer. The desktop
   behind the menu is only lightly dimmed (22% on dark themes, 14% on
   light ones), with no vignette. No blur anywhere.
2. **The menu.** One card, 980 × 640 at most, in the middle of the screen;
   its size never changes, whatever it shows:
   - a strip of tabs on the starting edge (the right one when the shell is
     right to left): Apps, Settings, Switches, Install, Power. Each holds
     some of `actions.json`'s groups (Settings: Setup, Style, Projects,
     Update; Switches: Switches, Tools; Power: System), each group in
     exactly one tab. The chosen tab is a tile filled with the accent and
     a dark icon. Ctrl+Tab and Ctrl+Shift+Tab move between them;
   - Apps is the home: a greeting by the hour ("Good evening"), the pill
     search field, the apps used most as large tiles (Alt+1 to Alt+6), a
     hairline, then live tiles: Wi-Fi with its network, Sound with a slider
     that answers in the same frame, the theme, the battery where there is
     one. The arrows move over the tiles, Enter opens one, Left and Right
     move a chosen slider. All apps opens the grid of every app;
   - the other tabs list their groups as sections; Appearance, Keyboard
     and Install open inside the card;
   - typing searches everything from any tab: sections, lit letters, sums
     (ADR 0217); Esc clears the words, then goes back, then home, then
     closes.
3. **One kit, one set of tokens.** `MenuTab`, `AppTile`, `LiveTile` and
   `LineSlider` beside `Surface`; inner parts softly rounded with one size
   (`Theme.radiusInner` 12, `radiusSmall` 8, pills and dots half their
   height); type in Inter with Vazirmatn for Persian, numbers in tabular
   figures, no monospace and no capitals; one motion set
   (`Theme.motionFast` 110 ms for a press or a hover, `motionSlow` 200 ms
   for a view arriving, one curve, `OutQuint`), every duration 0 with
   reduced motion. Every control dips the moment it is pressed.
4. **Motion on the render thread only.** The reveal is an
   `OpacityAnimator` and a `ScaleAnimator` on the card (from 40% and 97%,
   so the first frame after the key already shows the menu) and one on
   the dim; views cross-fade with `OpacityAnimator`s; the list's light
   glides by its own position. No `NumberAnimation`, no animated size, no
   timer under 100 ms, no clock read in a binding.
5. **Search off the typing path.** `Menu.index` folds every title and
   word once, when the list changes (lower case; the Arabic yeh and kaf
   read as the Persian ones; Persian digits as digits); a key runs
   `MenuText.rank` over it and nothing else. The apps used most are read
   when the menu opens.
6. **Measured.** `tests/menu_perf_test.sh`: the code rules above; one
   key's search over a 500-entry index within 4 ms at the 95th
   percentile and within 15% of the stored baseline at the machine's own
   speed; and, in CI's headless compositor, the real shell opened and
   closed 20 times: the time from the call to the first drawn frame
   against the stored software-rendering baseline (+15%) and the memory
   growth (at most 12 MiB).

## Budgets (design targets on a GPU; CI gates against baselines)

| | Target |
|---|---|
| Key to first frame | one frame (16 ms at 60 Hz, 8 ms at 120 Hz) |
| Fully open | 200 ms, no dropped frames at 120 Hz |
| One key's search, 500 entries | under 4 ms (0.26 ms measured in node) |
| Shell start | at most +20 ms |
| Memory while open | at most +10 MB per screen |
| Script per frame | none |

CI renders in software and is not a GPU: its numbers are gates against
regressions, not these targets. Not checked: any GPU, real screen, real
session or real hardware timing.

## Consequences

- The menu no longer walks groups with Enter and Back: a group is a
  section of its tab. `menu <group>` over IPC opens that group's tab
  (`menu apps` opens All apps).
- Panels, the bar and the lock screen still wear the old look until their
  own pull requests move them onto the kit.

## Tests

- `tests/menu_perf_test.sh` (new): the code rules, the timed search, the
  live menu in a headless compositor (CI).
- `tests/shell_logic_test.sh`: folding, the index and ranking, the
  greeting, the tabs (every group in exactly one), a tab's sections, the
  home's moves, the count, the theme's name.
- `tests/shell_appearance_test.sh`, `tests/shell_hci_test.sh`: every
  duration from the motion set; the menu wears no frame.
