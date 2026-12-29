# ADR 0367: The bar and the panels take the menu's look; no line on a clicked cell

- Status: accepted (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0256 (how a bar cell answers), ADR 0346 (one light at a time), ADR 0208 and 0340 (keys at a panel's foot, then none in the menu), ADR 0335 (notification cards)
- Changes: `CellFace.qml` (no line, no ring), `BarCell.qml`, `Bar.qml` and `Tray.qml` (hover gated by the keys, real pointer moves reported), `FocusRing.qml` (the keys' soft fill), `ListRow.qml`, the Bluetooth, Keys and Project panels, `Toasts.qml`, every panel's key-hint footer (`KeyHints.qml` removed), `Soon.qml` (new), `DefaultsView.qml`, `InstallView.qml`

## Context

Saman, item 4 of his list on 2026-12-29: a whole stability review of the
shell; "remove the line that appears on the bar capsule hover when you
click an icon"; hovers and panels simple, stable, keyboard-first.

The line was CellFace's `threadLine` (ADR 0256): a 2 px accent strip
along the cell's edge toward the desktop, grown from the middle with a
ScaleAnimator, drawn on every cell that opens a panel or a menu (each
BarCell with a `page`, the launcher's Simurgh, every tray icon) for as
long as that panel was open. A click opens the panel, so a click drew
the line under the capsule's rounded fill (ADR 0347 rounded the fill;
the line stayed square and full width).

The review found the same kind of mark elsewhere, against the rules the
menu already follows (ADR 0346: a soft fill only, one light, the keys'
light is the pointer's light, no ring, no key-hint footer):

1. Bar mode drew a square accent ring (`ringRect`) on the keys' choice.
2. On the bar the pointer's fill and the keys' fill could both show: bar
   cells, the launcher, the tray and the workspaces ignored
   `Ui.keysShown` and never reported a pointer move.
3. `FocusRing` drew a 2 px accent ring on any control with active focus,
   and a click gives Button and ListRow focus: a click left a ring.
   ListRow never reported a pointer move, so a click could not hand the
   light back.
4. A Bluetooth card the keys were on wore a 1.5 px accent edge and an
   accent icon; the Keys panel's chosen row wore `accentSoft` (the dark
   band) and a 2 px accent ring; a notification card under the pointer
   turned its edge accent.
5. Nine panels still had a key-hint footer (Calendar, Firmware,
   Keyboard, Keys, Media, Notifications, Power, Time, Updates) and the
   Project panel a row of key caps at its foot.
6. CI's Arch job logged "TypeError: Property 'indexOf' of object
   DefaultsView ... is not a function" and "Property 'takeKeys' of
   object InstallView ... is not a function": `Qt.callLater` kept a
   page's function after the menu closed and the page was destroyed,
   and ran it then.

## Decision

- A bar cell is only ever a fill: neutral under the pointer, tinted with
  the accent while its panel (or a switch) is on, the danger fill when
  it warns. No line, no ring, on any cell, at any moment.
- One light on the bar: a hover shows only while the pointer has the
  light, bar mode's choice only while the keys have it, and the choice
  is drawn exactly as a hover is. Every hover on the bar reports real
  pointer moves (`Ui.pointerMoved`), so moving the pointer puts the
  keys' light out, and a key that moves puts the pointer's out.
- `FocusRing` keeps its name and places and becomes the keys' light:
  `Theme.cursorFill` under the control's content, only while
  `Ui.keysShown`. Nothing shows after a click.
- No accent edge or band marks the keys or the pointer on a Bluetooth
  card, a Keys row or a notification card: the soft glass does
  (`Theme.cursorFill`, or the surface tinted with `Theme.glassHover`).
  Red still marks a critical card and an armed Bluetooth card.
- No panel has keys at its foot; `KeyHints.qml` is removed. The keys
  work as before. The pure `hints()` functions in `MediaLogic.js`,
  `KeysLogic.js` and `ProjectLogic.js` stay with their tests for now.
- Work a page puts off to after the frame goes through its own `Soon`
  (a zero-interval Timer that is the page's child and runs each function
  once, as `Qt.callLater` would), so it stops with the page. Defaults
  and Install use it; other `Qt.callLater` calls on singletons or on
  items that outlive their page are left as they are.

## Consequences

- An open panel's cell is marked by its tint and its accent icon, which
  were already there; nothing grows or fades along the bar's edge.
- The keyboard is never less visible than the pointer: wherever it
  stands it wears the same fill the pointer would.
- Tests: `bar_cell` (no line or ring at any moment of a click, bar
  mode's choice is the hover's fill, one light on the bar),
  `shell_one_light`, `menu_keys` (a page closed while its service
  answers says nothing), `shell_defaults` and `shell_install` (no
  `Qt.callLater` on the page), and the panel tests now check the footer
  is gone.
