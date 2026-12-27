# ADR 0340: The System tab

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0245 (the menu's tabs), ADR 0255 (the menu by the keys), ADR 0342 (one Esc)
- Changes: `shell/launcher/SystemView.qml`, `shell/launcher/BarView.qml`, `shell/launcher/SysListView.qml` (new), `shell/launcher/Launcher.qml`, `shell/services/MenuText.js` (the tab's title), `shell/services/Menu.qml` (`openId`), tests

## Context

The menu's Settings tab was a long list of its four groups, Setup,
Style, Projects and Update, one row per action, 30 rows deep. Moving the
bar took four of them (one per edge); the restarts sat between the time
zone and the firmware; the password lived under Update. It read as an
index, not as a place to change your computer.

## Decision

1. **Settings is System.** The tab is named System, and choosing it opens
   its grid as a page of the card, as Install does.
2. **Five sections, side by side, each a column.** Connect (Wi-Fi, Bluetooth,
   Sound, Display), Look (Bar, Appearance, Themes), Input and apps
   (Keyboard, Default apps, Shortcuts), Every day (Power, Notifications,
   Date and time, Security), Care (Updates, About, Fix a problem). A
   tile shows its icon, its name and, when the shell knows it, a word on
   how it stands now (the network, the bar's edge, the theme, the
   layouts, the power mode, do not disturb); it never shows a value it
   does not have. A chevron marks a tile that opens a page of the menu.
3. **Pages of System.** Bar is a small screen: the bar on its edge,
   the other edges waiting; a click on one or the arrow toward it moves
   the bar at once, R puts its icons back in order, and Bar mode is
   named with its key. Security (password, fingerprint), Updates
   (Simurvan update, earlier systems, firmware, time from the network)
   and Fix a problem (the four restarts and the health check) are short
   lists of the menu's own actions. Back from each is System.
4. **The keys.** Up and Down walk a column, round at its ends; Left and
   Right go to the next column as drawn (mirrored right to left), on the
   same row or a shorter column's last tile, the row kept, round at the
   ends; Enter or Space opens. A letter goes to System's search,
   and its words to the menu's search, which finds every setting; with
   the words gone the grid is back. Backspace goes back, Esc closes the
   menu (ADR 0342).
5. **Every action stays found by the search.** Media, Calendar and
   Projects leave the grid (they live on the bar); nothing is removed
   from the menu.

## Consequences

- The tab's rows are no longer a list to walk; the menu's search is the
  way to a single action.
- Touchpad and Fonts get their own tiles with their own pages (later
  ADRs); until then the pointer is on Keyboard's page.
