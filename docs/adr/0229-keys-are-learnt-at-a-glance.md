# ADR 0229: Keys are learnt at a glance

- Status: proposed (2026-12-17)
- Builds on: ADR 0187 (every part opens its own panel; the Keys panel on SUPER+/), ADR 0196 (one list of every action, actions.json), ADR 0208 (quiet panels, key hints once the keyboard is in use), ADR 0228 (every panel tested on the installed system)
- Changes: ADR 0187 (the Keys panel was a filter over two columns of small caps), the KeyChord drawn since ADR 0187

## Context

The Keys panel (SUPER+/) listed all 36 keys of actions.json in two columns
of 18 px caps in 10 px type, under a field that filtered by title. Nothing
said which keys matter most, a group could not be shown alone, a key could
not be asked about by pressing it, nothing could be run from the panel, and
a chord's caps were in whatever order the file wrote them, with SUPER
spelled out. Saman asked for a Keys panel that is faster and easier to
learn than any he has used, in the language of the other panels: the
answer first, large type for the main fact, chips, one drawer at a time,
no description lines, line icons, theme colours only, the keyboard's
letters and digits for its tools, nothing polling while closed. He chose
the changes below on 2026-12-17. Changing or rebinding keys is not part of
it.

## Decision

1. **The answer first.** The panel opens on the keys used most, in large
   caps (36 px) with their names in 16 px type, three to a row: the
   Simurvan menu, Terminal, Files, Close window, Keys and Lock. They are
   marked in actions.json as `top_keys`, an ordered list of action ids
   (most used first), so the list is data the tests hold, not a choice
   hidden in QML. Once a key is asked about (a word typed, a chord
   pressed, Up or Down, a click), the answer takes their place: the chord
   in large caps and what it does in 26 px type under it, in a band as tall as the keys it replaces, with a Run button where
   the key does one thing. A chord that is no action says "Not used", and
   any SUPER+Alt chord says it is the person's own (keys.lua never binds
   it). A word that finds nothing says so in the same place.
2. **Groups as chips.** Open, Window, System and Tools are chips 1 to 4 and
   All is 0; the digit keys switch, a click does too. One group is shown at
   a time, split into two calm columns under one heading when it has more
   than six keys; the list keeps the height of the tallest group whichever
   chip is on, so nothing moves; All shows every
   group, Open and Window on the left, System and Tools on the right. The
   list reads down the left column, then the right, and that is the order
   Up and Down move in. A list taller than the screen allows scrolls and
   keeps the selection in view.
3. **Find a key by a word or by pressing it.** Typing filters every group
   at once: all words in the title, or all words in the key's names (a word
   of one or two letters is the key itself, so "ctrl w" finds Wi-Fi and
   never Power; "enter", "esc", "slash", "arrows" find those keys). A chord
   the panel receives with Ctrl, Alt or Super held is looked up at once.
   Every Simurvan key starts with SUPER, and Hyprland takes a bound SUPER
   chord before any window sees it, so the panel cannot catch those: they
   do their work as always. The panel therefore looks a chord up *with
   SUPER*: Ctrl+W asks about SUPER+Ctrl+W. For a key with no modifier
   after SUPER (SUPER+E, SUPER+Enter), Tab (the "Press a key" chip) waits
   for the next key: E then asks about SUPER+E; Esc stops waiting. Shift is
   typing, except while waiting (Tab, then Shift+S is SUPER+Shift+S), and
   is left out of a symbol's chord (it is how / is typed on many
   keyboards). A SUPER chord nothing binds (SUPER+Z, SUPER+Alt+X) does reach
   the panel and is looked up as it is. A family (SUPER and an arrow, SUPER
   and a digit) matches by its pattern. The hit's row is selected in its
   own group and the answer shows above.
4. **Enter runs the key.** Up and Down move the selection, Enter (or Run,
   or a double click) closes the panel and runs the key's action as its key
   does: a `shell:` action through the shell's IPC call that keys.lua runs
   (`qs -p <shell> ipc call shell <call>`); every other action (an app, a
   window action, a command) through the very dispatcher keys.lua bound the
   key to, which keys.lua now hands out by id as `simurvan.action(id)` and
   the shell asks for with a Hyprland dispatch
   (`simurvan.action("app:terminal")`). A screenshot waits 220 ms for the
   panel to leave the screen, as the menu's tools do. Enter on a family
   runs nothing and says "press it yourself"; Enter on Keys closes it.
5. **Readable keycaps, one component.** `KeyChord` draws every chord in the
   order it is said: SUPER, Ctrl, Alt, Shift, then the key, whatever order
   the file writes. SUPER is a theme line icon, a diamond (`super` in
   Icons.js), drawn with stroke 2; every other key is its short name (Ctrl,
   Shift, Enter, Esc, Space, /). Caps are 24 px with 12 px type, 36 px with
   17 px for the large ones, a slightly deeper lower edge so they read as
   keys. The panel's header says what the symbol is (the SUPER cap and
   "Super"). The same component draws the bar's tips (now 34 px tall) and
   the menu's selected-row key.
6. **What can be plain is plain:** `shell/services/KeysLogic.js` (the order
   and caps of a chord, the top keys, the chips, the digit's group, the
   word search, the two columns, a key press as a chord, the chord's
   action, the free words, what Enter runs, the keys at the foot), run by
   the test with node. The page holds no timer; nothing runs while it is
   closed (the page is loaded only while open).

## Consequences

- actions.json gains `top_keys`; Hyprland's reader (hypr/json.lua) reads it
  as Python does. keys.lua gains `simurvan.action`, a table of the
  dispatchers it bound, by action id; user layers that rebind a key change
  what the key does but not what `simurvan.action` returns for its id.
- The keys at the panel's foot (shown once the keyboard is in use): Type,
  Tab, 0–4, ↑↓, Enter, Esc; while waiting, Any key and Esc.
- Ctrl+A, Ctrl+C and the like no longer edit the search field: in this
  panel they are lookups (SUPER+Ctrl+A is Sound, SUPER+Ctrl+C is Calendar).
- What the panel cannot see: a bound SUPER chord pressed while it is open
  is Hyprland's and runs (SUPER+Q closes the window behind; SUPER+Ctrl+W
  closes Keys and opens Wi-Fi). Catching those would need Hyprland to stop
  handling its binds while the panel waits (a submap, or the keyboard
  shortcuts inhibit protocol for a layer surface); neither is done here.
- `Shortcuts.groups` (the old key sheet) stays for its readers; the page
  reads `Actions.all`, `Actions.keyGroups` and `Actions.topKeys`.
- Not verified on a real compositor session: that a Hyprland dispatch of
  `simurvan.action("…")` is evaluated in the config's Lua state, where
  `simurvan` lives (the installed-system test now checks it by opening a
  terminal from the panel); which SUPER chords reach the layer; real
  keyboards beyond the US and German layouts. The previews run the shell
  under a headless compositor without Hyprland.

## Tests

`tests/shell_keys_test.sh` (new, 43 checks; 39 fail on the commit before):
the top keys and their order, the chips and digits, All and one group as
two columns (a group of six or fewer in one), the list as tall as the
tallest group, the word search, a key press as a chord with SUPER assumed,
families, the free words, what Enter runs for every bound action, the
keycaps' order and symbol, one KeyChord everywhere, Theme colours only, no
timer, and this record. `tests/qmp_shots_test.sh`: the runner types Ctrl
alone with a key (`{ctrl-d}`). `tests/panels_e2e_test.sh`: the guest's
Keys panel now types "battery" and Enter (the Battery panel opens), Ctrl+D
and Enter (Display opens) and "terminal" and Enter (a terminal opens,
through `simurvan.action`). `tests/actions_test.sh`: `top_keys` are
actions with keys, none twice, and keys.lua hands out its dispatchers.
`tests/hypr_lua_check.py`: under Hyprland's API stubs,
`simurvan.action("app:files")` and `simurvan.action("window:close")` are
the very dispatchers bound to SUPER+E and SUPER+Q, and a family has none.
