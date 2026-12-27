# ADR 0341: The Shelf

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0190 (the switches in the bar), ADR 0192 (a calm bar), ADR 0245 (the menu's tabs), ADR 0282 (the bar's cells in order)
- Changes: `shell/bar/Shelf.qml` (new), `shell/bar/Bar.qml` (the shelf's mark and window), `shell/services/Ui.qml` (`shelfOpen`, `openShelf`, `closeShelf`, `toggleShelf`), `shell/services/Toggles.qml` (`toggleRecord(whole)`, `pickColour`), `shell/services/BarOrder.js` (the `shelf` cell), `shell/services/Menu.qml` (`shell:shelf`), `shell/services/MenuText.js` (no Switches tab), `shell/shell.qml` (`shelf()`), `system/usr/share/simurvan/actions.json` (SUPER+Comma), `crates/simurvan-system/src/baseline.rs` and `packaging/programs.tsv` (hyprpicker), tests

## Context

The switches (Do not disturb, Night light, Keep awake) and the capture
tools sat in two places: dim icons in the bar in bar mode, and a Switches
tab in the menu. In the bar they were out of reach until bar mode; in the
menu they were one tab among seven, four keys away. A switch is a thing
you reach for in the middle of something else: it wants to be one move
away, and out of sight the rest of the time.

Revealing the off ones inside the bar when it is pointed at grows the
bar under the pointer: the icons move while you aim at them.

## Decision

1. **One shelf, out of the bar.** The switches and the capture tools are
   one row of icons, the Shelf: Do not disturb, Night light, Keep awake,
   Talk to the model, then a hairline, then Screenshot of an area,
   Screenshot of the screen, Record an area, Record the screen and Pick a
   colour. Icons only; the one pointed at, or chosen by the keys, says its
   name, its state and its letter in one bubble over it.
2. **Its own layer, over its mark.** A mark in the bar (the `shelf` cell,
   before the switches) opens the shelf on the bar's inner side, centred
   over the mark and kept inside the screen. Nothing in the bar moves. It
   is a layer surface of its own, never a popup: a popup's keyboard grab
   needs a click of the shell's own to start from, and a key bound in the
   compositor gives none.
3. **By the pointer.** Resting 140 ms on the mark opens it (a glance on the
   way elsewhere does not); it closes 380 ms after the pointer has left
   both the mark and the shelf. A click on the mark opens or closes it.
4. **By the keys.** SUPER+Comma opens it on the screen in use with the
   keyboard; the same key closes it. Left and Right (and Tab) move, the
   ends meet, Home and End jump, Enter or Space does, each item's letter
   does at once (Z, L, E, T, S, A, R, W, C), Esc closes. A click anywhere
   else closes it and lets the keyboard go (a clear layer on every screen,
   only while it holds the keyboard, so a click on another screen lets it
   go too; the shelf sits one layer above it, Overlay
   over Top, so it stays on top whichever maps first). H in bar mode opens it with the keyboard
   too; SUPER+Comma over a shelf the pointer opened hands it to the keys in
   place. A key opens it on exactly one screen: the focused one, else the
   first.
5. **A switch stays, a tool goes.** A switch changes and the shelf stays
   open to show it; a tool takes the screen, so the shelf closes first and
   the tool starts 220 ms later, once the shelf is off the screen (the
   menu's wait before a capture), so no capture holds it.
   Closed by a click on its mark, it does not open again under the
   resting pointer until the pointer has left the mark. The Themes and
   Fingerprint rooms close (each by its own rule) before it opens, and it
   closes when either opens.
6. **What is not there is not shown.** Recording needs wf-recorder, a
   colour needs hyprpicker, which now comes on the medium beside
   wf-recorder (ADR 0324): without the program the item is left out,
   never a button that does nothing. Talk to the model has no engine yet:
   it is shown dim, says "coming soon" and does nothing.
7. **In the bar, only what is on.** An off switch is not in the bar
   (bar mode still unfolds every cell); an on one shows there as before.
   A recording shows its live cell with the time, as before.
8. **No Switches tab.** The menu's Switches tab is gone; its actions are
   still found by the search, and the IPC's `menu switches` and
   `menu tools` open the shelf (never close it; only SUPER+Comma toggles).
9. **The whole screen too.** `Toggles.toggleRecord(output)` records the
   screen the shelf was opened on (`wf-recorder -o`), carried from the
   shelf and checked against the screens, never looked up when the
   recording starts; with no name it records an area, as before.
10. **The row stays put.** Its items are fixed; what changes (a switch's
   state, the recording's time) is read where it is drawn, so a flip or a
   tick redraws no icon, and the name bubble is placed by the item's
   index.

## Consequences

- The menu has six tabs. The Keys panel lists SUPER+Comma under Tools.
- The shelf is one more layer surface, made only while open.
- Not measured: the time from the key to the shelf's first frame.
