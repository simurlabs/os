# ADR 0255: Every part of the menu by keyboard

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Builds on: ADR 0188 (the menu), ADR 0229 (the Keys panel), ADR 0218 (no footer of key hints), ADR 0208 (the keys shown once the keyboard is in use), ADR 0217 (its sections and the app grid), ADR 0245 (the menu's own look and its tab strip), ADR 0246 (one family of panels)
- Changes: ADR 0245's keys: Tab and Shift+Tab no longer step one row or tile (Ctrl+J/K, the arrows and Page Up/Down still do); they walk the menu's places

## Context

Saman (2026-12-21): the menu is not keyboard-first enough; its Settings,
Update and Install part "can't be reached with the keyboard".

ADR 0245 put the menu's tabs (Apps, Settings, Switches, Install, Power)
in a strip on the card's starting edge. The strip only answered the
pointer: from the keyboard the only way between tabs was Ctrl+Tab, shown
nowhere, and no key ever put the keys on the strip itself. Settings (with
its Update group), Install and Power were therefore out of reach for a
keyboard user who did not already know the chord. An audit of the rest
of the menu found more:

1. A page inside the card (Appearance, Install) had a Back button that
   only the pointer could press (Esc worked, the button did not).
2. Tab on a page's own background (the Install page and Appearance when
   they open) went to the window's first control, not into the page.
3. On the Install page, Up and Down from an app's button were taken by
   the list itself, so the app chosen and the button with the keys
   parted; Space did nothing.
4. In a right-to-left menu the home's tiles, the app grid, a choice of a
   few (Segmented) and the Keyboard page's layout chips are drawn
   mirrored, but Left and Right still moved as if left to right.
5. The Sound tile's mute was the pointer's alone.
6. Where the keys were was shown only on the tiles; a row of a tab's list
   chosen by the keyboard had the same quiet fill as one under the
   pointer, and the search field showed nothing.

## Decision

1. **Three places, Tab walks them.** The menu (not a page inside it) has
   three places for the keys: the search field, what is under it (the
   home's tiles, the app grid, a tab's rows or what was found) and the
   strip of tabs. Tab goes search, then rows, then strip, then search
   again; Shift+Tab goes back. Ctrl+Tab and Ctrl+Shift+Tab still step the
   tabs from anywhere, now from a page inside the card too. The walk is
   one pure function, `MenuText.zoneKey`, tested on its own. Who answers
   a key, on the rows and on the strip alike, is one more pure function,
   `MenuText.keyOwner`, the first that wants it: the Sound tile's slider
   (Left, Right and Space while the rows have the keys), then a page open
   inside the card (from the strip, Tab, Shift+Tab, Esc and the arrow
   toward the page go back into it), then the walk (never with Ctrl or
   Alt), then the search field (a key that types; Backspace too on the
   strip), then the view under the search.
2. **The strip by keyboard.** In the strip Up and Down choose a tab (Home
   and End the first and the last), Enter or Space opens it and puts the
   keys on its rows, Esc goes back to the search, and the arrow toward
   the rows goes to them. From the first tile of either home row, or from
   a tab's rows, the arrow toward the strip reaches it. Each tab is a real
   focus stop: from a page inside the card, Tab walks the page's controls
   and then the strip, and the strip's Tab goes back into the page.
3. **Typing goes to the search field from anywhere.** A key that types,
   pressed on the rows or the strip, goes to the search field and the
   keys go back there with it; Backspace on the strip too. Typing on the
   strip while a page is open inside the card closes the page first, so
   the words land in the search and show what they find.
4. **One visible ring, in the accent.** The place with the keys wears the
   theme's accent ring, 2 px: the search pill, the chosen row or tile, or
   the tab in the strip (around its tile, a step out). There is one ring
   at a time: a tile (AppTile, LiveTile) wears it only while the rows
   have the keys (its `ring`); while the search has them the chosen tile
   keeps only its quiet tone (what Enter opens), and while the strip has
   them the rows show no choice.
   The pill's ring comes once a key moves (ADR 0208), so a menu opened
   and used with the pointer stays as quiet as before.
5. **Space opens, as Enter does,** on the rows and in the strip. On the
   Sound tile, Left and Right move the slider (it is drawn left to right
   in every language) and Space mutes or unmutes; Enter opens the Sound
   panel. In the search field Space is a space.
6. **Right to left follows the drawing.** In a right-to-left menu Left
   and Right swap on the home's tiles, in the app grid, on Segmented and
   on the Keyboard page's chips (`MenuText.screenArrow`), so an arrow
   always moves the way the screen is drawn; the strip, on the right,
   is reached with Right.
7. **Pages.** A page's Back is a Tab stop (IconButton `tabStop`), pressed
   by Enter or Space, with the focus ring. Tab on a page's own background
   walks into its controls, Shift+Tab out to the strip. On the Install
   page Space installs or removes the app chosen as Enter does, the app
   chosen wears the ring while the page has the keys, and Up and Down from
   an app's button carry the keys to the next app's button in that same
   key press. The list makes the rows that come into view only at its
   next layout, on the next frame; a key pressed before it (as soon as
   the page opens) found no row there and the keys stayed behind, so the
   page lays the list out first (`forceLayout`).
8. **No footer of key hints; one list of the keys.** ADR 0218 decision 6
   holds: the menu shows no row of keys. The ring is the hint: Tab moves
   it, and where it lands says what Enter will open. Every key inside the
   menu and the pages inside its card is written once, in the menu's own
   `MenuText.keys` (a key as actions.json writes one, and what it does).
   The Keys panel (SUPER+/, ADR 0229) reads it through `KeysLogic.sheet`
   as one more group after actions.json's, Menu on chip 5,
   found by a word like any key; they bind nothing, so Enter runs none of
   them and a chord pressed is still asked of the desktop's keys.
   docs/KEYBINDINGS.md has an "Inside the menu" section, row for row the
   same list. tests/shell_keys_test.sh fails when the menu (Launcher and
   the Appearance, Install and Keyboard pages) answers a key that is not
   listed as the very chord it is: each key the code answers is read with
   the Ctrl and Alt of its own clause (`k === Qt.Key_Down || (ctrl && k
   === Qt.Key_J)` is plain Down and Ctrl+J), so plain J on the Keyboard
   page is not covered by Ctrl+J. It also fails when the guide's section
   differs from the list.
9. **Speed.** Nothing here runs per frame or per search: a key computes
   one small step; the rings are bindings on a property that changes on
   a key. The menu's budget (tests/menu_perf_test.sh) is unchanged.

## Consequences

- Every tab, every entry of every tab (Settings with Update, Install,
  Power) and every control of the pages inside the card can be reached
  and used with the keyboard alone, and the keyboard always shows where
  it is.
- Tab no longer steps one row; muscle memory for that moves to the
  arrows (unchanged) or Ctrl+J/K.
- tests/shell_logic_test.sh checks `zoneKey`, `keyOwner`, `screenArrow`,
  `railMove` and the wiring; tests/shell_keys_test.sh the list of keys
  inside the menu, the Keys panel's fifth group and the guide; tests/menu_keys_test.sh presses real keys
  (qmltestrunner, offscreen) at the strip's tabs, a page's Back,
  Segmented right to left and the Install page, and at a small menu of
  the menu's own parts (AppTile, the Sound LiveTile, MenuTab) driven by
  `keyOwner`: one ring as Tab walks, Space on the Sound tile mutes and
  types nothing, typing on the strip with a page open searches. The
  window's next frame is held back, so its keys land before any part
  lays itself out at that frame, as on a fast machine. It runs
  in CI with small stand-ins for the two shell-runtime modules a tile
  imports (an app's icon path and its icon picture).
- Not checked: a screen reader walking the strip; a real session's key
  repeat on the strip.
