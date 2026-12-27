# ADR 0344: The Touchpad page, Enabled or Disabled, the touchpad turned off, and Default apps as its own section

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0200 (how panels answer), ADR 0205 (the touchpad and mouse), ADR 0227 (Keyboard in the menu), ADR 0340 (the System tab), ADR 0342 (one Esc)
- Changes: `shell/launcher/PointerView.qml` (new), `shell/launcher/KeyboardView.qml` (the pointer rows leave), `shell/launcher/Launcher.qml` (the `pointer` page), `shell/launcher/SystemView.qml` (the Touchpad tile), `shell/components/PanelRow.qml` and `shell/components/AppRow.qml` (the tick), `shell/components/Icons.js` (a touchpad icon), `shell/services/Pointer.qml` (`touchpadEnabled`), `shell/launcher/DefaultsView.qml` and `shell/services/Ui.qml` (a kind's drawer opened from System; System's row kept), `crates/simurvan-cli/src/pointer_panel.rs` and `main.rs` (tap to click read by its Lua name; `--touchpad on|off`), tests

## Context

Keyboard held two subjects: typing (layouts, the switch, how a held key
repeats) and, under them, the touchpad and the mouse. Someone looking for
tap to click had to know to open Keyboard and scroll past the layouts.
System's "Input and apps" (now "Input", with Default apps its own section) named Keyboard, Default apps and Shortcuts, and
nothing for the pointer.

A kept change was said as the words "✓ Kept" in place of the row's value:
a word to read for something a glance can see.

`simurvan pointer get` asked Hyprland for `input:touchpad:tap-to-click`,
the dashed name of the older config, while the Lua config the system
ships (`system/usr/share/simurvan/hypr/input.lua`), the Hyprland 0.57
stubs (`input.touchpad.tap_to_click`) and `pointer set`'s own rule all use
`tap_to_click`, as every other option read beside it does
(`natural_scroll`, `disable_while_typing`). Where the dashed name is not
known, `getoption` fails, and because `get` reads every option or none,
the whole page could stay empty.

## Decision

1. **Touchpad is a page of the menu** (`pointer`), named Touchpad, or
   Mouse on a machine with no touchpad. It holds what Keyboard held: tap
   to click, natural scrolling, ignore while typing (the three only with
   a touchpad), the mouse wheel and the pointer's speed. The header is
   the back chevron and the name; no key hints; a lit row is a soft fill.
   Up and Down move, Enter or Space flips, Left and Right step, Esc
   closes the menu, Backspace goes back (ADR 0342). An error from
   `simurvan pointer set` is said quietly under the header.
2. **Keyboard keeps typing only**: Typing, the layouts, the switch,
   Repeat, Wait and the try field.
3. **System, "Input and apps"**: Keyboard, Touchpad, Default apps,
   Shortcuts. The tile's word is "Tap to click" when tap to click is on,
   nothing otherwise; the search finds it by touchpad, mouse, pointer,
   tap, scroll and speed. Back from the page is System.
4. **A kept change is a green tick** (`Theme.success`) in place of the
   value for the same moment, with no word; the row still reads "Kept"
   aloud. Other things said on a row (Added Persian, Switch with …)
   keep their words.
5. **No Kept on the Touchpad page.** Each switch (Touchpad, tap to
   click, natural scrolling, ignore while typing, the mouse wheel) says
   **Enabled** in the accent with a check beside it, or **Disabled**,
   muted; Enter, Space or a click flips it, with no side arrows. The check is the row's
   state (PanelRow's `tick`), not a flash, and a screen reader hears
   Enabled or Disabled. The green Kept tick of point 4 stays for the
   pages that still say Kept (Keyboard's Repeat and Wait, Default apps).
6. **The touchpad itself turns on and off**: a first row, Touchpad, with
   the touchpad icon (the System tile wears it too; Mouse keeps the
   mouse icon), shown only when a touchpad is there. `simurvan pointer
   set --touchpad on|off` applies `hl.device({ name = "<touchpad>",
   enabled = false })` (Hyprland 0.57's per-device config) through
   `hyprctl eval` for every touchpad `hyprctl -j devices` lists, and keeps
   those lines in the panel's block of `~/.config/simurvan/input.lua`
   under the options line, so it holds after a restart. `pointer get`
   says `touchpad_enabled`, read from that block: off only when the block
   turns a device off, on otherwise. Turned off, the other touchpad rows
   stay visible and usable, and the keyboard turns it back on from this
   row; a mouse still works.
7. **`pointer get` reads tap to click as `input:touchpad:tap_to_click`**,
   and the dashed name only when that one is not known.

## Default apps is its own section (Saman)

"Input and apps" mixed two subjects again: how you type and point, and
which app opens what. Saman: Default apps gets a section of its own.

- System's sections are now six: Connect, Look, **Input** (Keyboard,
  Touchpad, Shortcuts), **Default apps**, Every day, Care. Default apps
  wears the window-of-apps icon.
- Its right column is the kinds `simurvan defaults list` reads (Web
  browser, Terminal, Text editor, Files, Mail, PDF and documents, Images,
  Video, Music, Archives), each with the app that opens it now as its
  word, no word when none does, and a chevron. Nothing is made up: the
  list not read yet, the section is one row, Default apps, the whole page.
- Enter on a kind opens the Default apps page with that kind's drawer
  already open, the keys on the app in use (`Ui.defaultsKind`, used once).
  Backspace closes the drawer, then returns to System on the same section
  and row (`Ui.systemSec`, `Ui.systemPick`, kept for any page System
  opens). The full page stays as it was: every kind, any drawer.
- The search finds each kind by its name and by "default", "app" and its
  id ("browser", "terminal", "editor"), with its path: Default apps ›
  Web browser.
- The menu's look holds here too: the header is the name alone, no key
  hints, a lit row is its soft fill alone.

## Consequences

- Keyboard is shorter, and the pointer is found where it is named.
- The tick needs no translation and no reading; a screen reader still
  hears the word.
- A switch's word says what it is now, not what just happened.
- The touchpad's on or off is kept by name: a touchpad that comes with a
  new name (another machine) starts on until turned off there.
- The page and the System tile read the pointer when they open, one
  `hyprctl` round each.

A touchpad turned off is still known when Hyprland leaves a disabled
device out of `hyprctl -j devices`: the names the kept block turns on or
off join the listed ones (`known_pads`), so the Touchpad row stays on the
page and turning it on reaches the device again.
