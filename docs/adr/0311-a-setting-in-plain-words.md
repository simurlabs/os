# ADR 0311: A setting in plain words

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0217 (the menu's rows, its sums), ADR 0303 (search in every language: `fold`), ADR 0306 (a setting found is the setting: `controlOf`, `LiveSettings`)
- Changes files: `shell/services/MenuText.js` (`command`, `commandLevel`, `commandNow`, `found`), `shell/services/LiveSettings.qml` (`facts`, `now`, `apply`), `shell/launcher/Launcher.qml`, `docs/KEYBINDINGS.md`; tests `tests/shell_logic_test.sh`

## Context

ADR 0306 made "bright" find the brightness slider. Setting it to a value
still took the arrows, five points a press. Item 3.3 of the alpha 3 plan
asks the menu to do what is typed: "brightness 40", "wifi off", "mute",
offline and the same every time.

A guess (fuzzy matching of a whole sentence, a model) would sometimes do
something not asked for, and a menu that changes a setting by mistake
loses trust at once. So the rule is a grammar small enough to be read in
full, and anything outside it is a search, as before.

## Decision

1. **A fixed grammar.** `MenuText.command(text, facts)` folds the words
   (`fold`: case, accents, every script's digits) and reads each as one
   of: a setting's name (longest first, so "night light" is one name), a
   value (a number 0 to 100, with or without %; on, off, up, down, max,
   min, mute, unmute; a power mode's name), "%" right after its number,
   or a word that says nothing (set, turn, switch, the, to, my). A
   hyphen joins two letters of a name ("wi-fi") and nothing else, so a
   number keeps its sign: "volume -100" is no command, never 100%. One
   setting and one value, in either order, at most six words. Any other
   word, a second setting or a second value, and it is not a command.
2. **No value is stretched to fit.** A value the setting does not take
   (brightness on, wifi 40), a number over 100, a power mode this machine
   does not offer, or a setting it does not have (`facts`, from
   `LiveSettings.has`, the rule ADR 0306 offers a control by) is no
   command. A value alone is a search ("balanced", "40"), except mute,
   unmute (the volume) and "power saver", which cannot mean anything else.
3. **The floor is said.** "brightness 0" sets the backlight's own floor
   (5%, ADR 0306) and its row says "Brightness to 5%, the lowest". Up and
   down move 10 points from where the setting is, inside its range
   (`commandLevel`).
4. **The microphone switch is its mute.** Its control is "Microphone
   mute", so "mic off" and "mute the mic" both mute it; "mic on" unmutes.
5. **A switch is set, never flipped blind.** `LiveSettings.apply` writes
   a switch the value said, by its own setter (`setOn`: `Status.setWifi`,
   `setDnd`, `setNightLight`, the adapter's `enabled`), and the volume's
   mute directly; `MenuText.commandWrite` decides: nothing when the
   switch is already so ("wifi off" with Wi-Fi off), the value said
   otherwise, also while the system has not said its state yet (Do not
   disturb before its first read is null: flipping it would have turned
   it on). Nothing is started to read or write.
6. **One row, first, Enter does it.** The command is the first row, above
   a sum and the search's own rows, named for what Enter does ("Wi-Fi
   off") with what the setting is now beside it ("now on",
   `commandNow`), and the setting's own icon. Enter does it and closes the
   menu; the rows under it are the search as before, so the setting's own
   control is one row down. It is not counted as an entry found. A screen
   reader hears "Wi-Fi off, Enter does it".

## Not done

- Words in other languages (Persian, Arabic): item 3.7 of the plan, with
  the menu's translations. Only digits of every script are read now.
- Undo of the change (item 3.4, the 5 s chip and Ctrl+Z).
- Relative words beyond up and down ("a bit brighter"), and steps other
  than 10.

## Tests

`tests/shell_logic_test.sh`: every form of the grammar, the order, digits
of other scripts, the floor, numbers over 100, the microphone's mute,
values alone, names alone, stray words, negative numbers and long lines
(no command), a switch written the value said before its state is known, a
setting this machine lacks, up and down inside the range, the row's
"now" words, the row not counted as found; the menu puts the row first
and Enter applies it through `LiveSettings`, a switch set only when it
differs, its name for a screen reader. They fail before this change.

Not checked: a real session (the menu was drawn headless; brightness,
Wi-Fi and power mode are stand-ins there).
