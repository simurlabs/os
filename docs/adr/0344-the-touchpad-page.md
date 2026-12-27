# ADR 0344: The Touchpad page, and a tick for a kept change

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0200 (how panels answer), ADR 0205 (the touchpad and mouse), ADR 0227 (Keyboard in the menu), ADR 0340 (the System tab), ADR 0342 (one Esc)
- Changes: `shell/launcher/PointerView.qml` (new), `shell/launcher/KeyboardView.qml` (the pointer rows leave), `shell/launcher/Launcher.qml` (the `pointer` page), `shell/launcher/SystemView.qml` (the Touchpad tile), `shell/components/PanelRow.qml` and `shell/components/AppRow.qml` (the tick), `crates/simurvan-cli/src/pointer_panel.rs` (tap to click read by its Lua name), tests

## Context

Keyboard held two subjects: typing (layouts, the switch, how a held key
repeats) and, under them, the touchpad and the mouse. Someone looking for
tap to click had to know to open Keyboard and scroll past the layouts.
System's "Input and apps" named Keyboard, Default apps and Shortcuts, and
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
5. **`pointer get` reads tap to click as `input:touchpad:tap_to_click`**,
   and the dashed name only when that one is not known.

## Consequences

- Keyboard is shorter, and the pointer is found where it is named.
- The tick needs no translation and no reading; a screen reader still
  hears the word.
- The page and the System tile read the pointer when they open, one
  `hyprctl` round each.
