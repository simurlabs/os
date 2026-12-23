# ADR 0274: One width for every panel

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0187 (where a panel opens and how big it is)
- Changes: `shell/panels/Panel.qml`; new `shell/components/PanelFrame.qml`; `shell/services/Ui.qml`; the pages' `preferredWidth` (Display, Wi-Fi, Firmware, Notifications, Time removed; Calendar, Keys, About, New project marked `sheet`); new `tests/shell_panel_size_test.sh`

## Context

Saman (2026-12-23): every panel should be the same size. Each page chose
its own width (400 by default, 440, 480 or 560), so moving from one cell
of the bar to the next made the card jump sideways and each page read on
a different column. A page taller than the screen's room was cut at the
card's edge, except Display, which scrolled on its own.

## Decision

1. **One width**, `Ui.panelWidth`, 440 px for every panel opened from
   the bar: Wi-Fi, Bluetooth, Sound, Display, Battery, Power, Keyboard,
   Media, Notifications, Updates, Time and Firmware. Two columns of
   controls fit, a network name of 32 characters fits on one line, and
   the card leaves the rest of a 1366 px screen free.
2. **The height follows the page** up to one shared limit,
   `Ui.panelMaxHeight` (600 px), and the room the screen leaves above or
   under the bar. A card never shows empty space under a short page.
   The tallest everyday page, Wi-Fi with four networks, is 507 px.
3. **Past the limit the page scrolls inside the card**: the card holds
   the page in one `PanelFrame` (a plain Qt Quick Flickable) that is
   interactive only when the page is longer, scrolls the least that
   shows the focused row with an 8 px margin, starts each page at its top, and keeps the focused row in
   view as Up/Down, J/K or Tab move. No page needs its own scrolling for
   this.
4. **Sheets keep their own size**: Calendar (the large square, ADR
   0216), Keys (the full list of keys), About and New project are bigger
   views of their own and say `sheet: true`.

## Consequences

- Display (560 px), Wi-Fi and Firmware (480 px) are now 440 px; their
  rows were checked at 440 px on screens at scale 1 and 2.
- One place sets the size; a new page needs nothing to get it.
- `tests/shell_panel_size_test.sh` fails when a page sets a width of its
  own without being a sheet, and drives `PanelFrame` under Qt's
  qmltestrunner: a long page scrolls the least to the focused row and
  never past its end, a short page never scrolls, a new page starts at
  its top (Greptile's review on #327).
