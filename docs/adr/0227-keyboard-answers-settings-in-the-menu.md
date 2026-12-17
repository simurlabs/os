# ADR 0227: Keyboard answers on the bar, its settings live in the menu

- Status: proposed (2026-12-17)
- Builds on: ADR 0190 (the bar's keyboard cell and panel), ADR 0195 (the menu in groups, Appearance inside it), ADR 0200 (how panels answer), ADR 0205 (Keyboard and touchpad, one calm panel)
- Changes: ADR 0190 decision 6 (the bar's panel added, ordered and removed layouts and set the switch and repeat), ADR 0205 decisions 1-5 (one panel held the layouts, the add field, the switch, repeat, wait, touchpad and mouse), ADR 0200 rule 1 as ADR 0205 applied it (the line under the large name said "Typing now" and what just changed)

## Context

The Keyboard panel (ADR 0205) opened over the bar's layout cell and held
everything: the layout typing now, the layouts as rows, an add field, the
switch, repeat and wait, a field to try typing, and five touchpad and mouse
rows. Someone who clicks the bar's layout wants one answer, which layout
types now and how to switch, and to switch; the rest is set once and was in
the way, and the panel was as tall as the screen allowed. Adding a layout
meant knowing its English name and typing it into a field that showed three
results at a time, with no sign of which languages exist or which layouts a
language has. Saman approved the change below on 2026-12-17.

## Decision

1. The bar's panel (SUPER+CTRL+K, a right click on the bar's layout, Shift+K
   in bar mode) shows only the answer: the layout typing now in large type
   (26 px times the text scale), under it the key that switches ("Alt+Shift
   switches", only with two layouts or more), and the person's layouts as
   chips, each with the two letters the bar shows and its name. The one
   typing is filled with the accent; the keyboard's chip a soft accent.
   Left and Right (H, L) move between chips, Enter, Space or a click types
   with the chosen one at once (`hyprctl switchxkblayout all N`, through
   `Keyboard.use`). No add field, no repeat or wait, no touchpad or mouse,
   no description lines; colours from the theme only.
2. With one layout the panel shows it and one quiet chip, "Add a layout"
   (a 22 px line icon, stroke 2), which opens the menu's Keyboard straight
   on its list of languages.
3. The settings move into the Simurvan menu, as Appearance did (ADR 0195):
   Setup › Keyboard is a menu page (`menu:keyboard` in `actions.json`,
   group setup) built only while open in the menu's own card. Its search
   words are keyboard, layout, language, typing, Persian, Farsi, input,
   switch, repeat, wait, touchpad, mouse, pointer and speed, so typing any
   of them in the menu reaches it. The bar's panel keeps its key
   (`panel:keyboard`, SUPER+CTRL+K) and leaves the menu's groups, so Setup
   lists Keyboard once. The menu shows the two letters of the layout
   typing beside the entry.
4. Its first row is Typing, with the layout typing now as its value. Enter
   or a click opens the list of languages: a search field ("Persian", "fa",
   "Farsi", "ir", "German"; the two letters the bar shows find a language
   too), then the languages, the person's own first when nothing is typed.
   Up and Down choose a language and open it: its layouts as chips, its
   own layout ("Standard") first, then its variants by their own words
   ("with Persian keypad"), then layouts of other languages it
   holds ("Azerbaijani (Iran)"). Left and Right choose a chip, starting on
   the first not yet added; Enter or a click adds it. A layout already
   added shows a check and the accent; its language says "Added". Esc
   closes the list, Esc again goes back to the menu.
5. Below Typing, as before (ADR 0205): your layouts in order (Alt+Up and
   Alt+Down move one, Delete twice removes it), the switch, Repeat, Wait,
   the field to try typing, and the touchpad (only when there is one) and
   mouse rows. What just changed is said on the Typing row for 1.8 s; an
   error in red under it.
6. One drawer at a time: while the list of languages is open, the rows
   below your layouts rest (hidden), so the card never grows past the
   screen; your layouts stay in sight to show what was added.
7. What can be plain is plain: `shell/services/KeyboardLogic.js` (the
   switch choices and their words, the line under the name, languages with
   their layouts and chip words, where the chip cursor starts, the step),
   run by the test with node.

## Rules this overrides

- ADR 0190 decision 6: the bar's panel no longer adds, orders or removes
  layouts or sets the switch and repeat; the menu's Keyboard does. The bar
  cell, its click (next layout) and right click (the panel) are unchanged.
- ADR 0205 decisions 1-5: the summary line no longer says "Typing now" or
  what just changed (the change is said on the menu's Typing row); the
  layouts as rows, the add field, the switch, repeat, wait and the touchpad
  and mouse rows move to the menu's Keyboard unchanged in behaviour; the
  add field becomes the list of languages.
- ADR 0200 rule 9 (the keyboard never falls off) now holds in the menu's
  Keyboard: after a move or a removal the keyboard stays on the layout, as
  ADR 0205 had it on the panel.

## Consequences

- Every keyboard function stays reachable by keyboard: switching on the
  bar's panel (and the bar cell), the rest under SUPER+Space, Setup,
  Keyboard, or by typing a word of it.
- The menu no longer steals the keys from a page it opens on (Appearance,
  Keyboard): its field takes them only at the search.
- Picking a layout on the bar's panel calls `hyprctl` from the shell, as
  the login screen already does; `simurvan keyboard` is unchanged.
- Not verified on a real Hyprland session, with real keyboards, touchpads
  or mice, or with real keyboard and pointer input; the previews use a
  stand-in for `simurvan keyboard get|set` and `simurvan pointer` under a
  headless session, with the real `simurvan keyboard list`.

## Tests

`tests/shell_keyboard_test.sh` gains 28 ADR 0227 checks (49 in all; the 28
fail on the commit before): the bar's panel holds only the answer, its
chips and keys, `Keyboard.use`, the one-layout "Add a layout", the menu
page and its words, Typing first with the list of languages, the marked
added layouts, one drawer, the menu keeping a page's keys, and the pure
part run with node. The settings checks of ADR 0205 now read
`shell/launcher/KeyboardView.qml`; `tests/shell_hci_test.sh` (ADR 0205
rows) and `tests/shell_bar_test.sh` (layouts added through `simurvan
keyboard set`) read the same file.
