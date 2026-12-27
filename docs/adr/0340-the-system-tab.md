# ADR 0340: The System tab

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0245 (the menu's tabs), ADR 0255 (the menu by the keys), ADR 0342 (one Esc)
- Changes: `shell/launcher/SystemView.qml`, `SystemRow.qml`, `SystemLists.js`, `BarView.qml`, `SysListView.qml` (new, in `shell/launcher/`), `shell/launcher/Launcher.qml`, `shell/services/MenuText.js` (the tab's title), `shell/services/Menu.qml` (`openId`), tests

## Context

The menu's Settings tab was a long list of its four groups, Setup,
Style, Projects and Update, one row per action, 30 rows deep. Moving the
bar took four of them (one per edge); the restarts sat between the time
zone and the firmware; the password lived under Update. It read as an
index, not as a place to change your computer.

## Decision

1. **Settings is System.** The tab is named System, and choosing it opens
   its two columns as a page of the card, as Install does.
2. **Two columns, rows under each other.** On the left the five
   sections: Connect (Wi-Fi, Bluetooth, Sound, Display), Look (Bar,
   Appearance, Themes), Input and apps (Keyboard, Default apps,
   Shortcuts), Every day (Power, Notifications, Date and time, Security),
   Care (Updates, About, Fix a problem). On the right the settings of the
   section chosen, there as soon as the arrow lands on it: no Enter to
   look inside. A setting shows its icon, its name and, when the shell
   knows it, a word on how it stands now (the network, the bar's edge,
   the theme, the layouts, the power mode, do not disturb); it never
   shows a value it does not have. A chevron marks a setting that opens a
   page of the menu. One long list would not fit the card; a grid read as
   tiles to hunt through (Saman, 2026-12-27).
3. **Pages of System.** Bar is a small screen: the bar on its edge,
   the other edges waiting; a click on one or the arrow toward it moves
   the bar at once, R puts its icons back in order, and Bar mode is
   named with its key. Security (password, fingerprint), Updates
   (Simurvan update, earlier systems, firmware, time from the network)
   and Fix a problem (the four restarts and the health check) are short
   lists of the menu's own actions. Back from each is System.
4. **The keys.** Up and Down choose, round at the ends; Right (Left in
   a right-to-left menu) or Enter goes into the settings, Left or
   Backspace back out; Enter or Space opens a setting, Right opens one
   with a chevron. A letter searches every setting here and the actions
   inside its pages, each shown with the page it lives in (Fix a problem
   › Restart Wi-Fi); Up, Down and Enter work in what it found.
   Backspace on the sections goes back, Esc closes the menu (ADR 0342).
5. **Every action stays found by the search.** Media, Calendar and
   Projects leave System (they live on the bar); nothing is removed
   from the menu.

## Consequences

- System has its own search, which also reaches inside its pages; the
  menu's search still finds every action.
- Touchpad and Fonts get their own tiles with their own pages (later
  ADRs); until then the pointer is on Keyboard's page.
