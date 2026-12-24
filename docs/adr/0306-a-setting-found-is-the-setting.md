# ADR 0306: A setting found is the setting

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0217 (the menu's words, sections and rows), ADR 0255 (the keys inside the menu), ADR 0245 and 0302 (the line slider, its glass groove), ADR 0246 (the switch), ADR 0286 (the segmented choice), ADR 0300 (rolling figures), ADR 0303 (search in every language)
- Changes files: `shell/services/Menu.qml`, `shell/services/MenuText.js` (`controlOf`, `controlStep`, `controlKey`, three keys in `keys`), `shell/services/LiveSettings.qml` (new), `shell/components/ResultControl.qml` (new), `shell/launcher/Launcher.qml`, `system/usr/share/simurvan/actions.json` (`shell:powermode`), `docs/KEYBINDINGS.md`; tests `tests/shell_logic_test.sh`, `tests/shell_keys_test.sh`

## Context

Searching "bright" found a row named "Display". Enter opened the Display
panel, where the brightness slider was one more step away. The same for
volume, Wi-Fi, Bluetooth, the switches and the power mode: the menu
pointed at the setting instead of being it. Part 2 of the menu
masterwork asks for a menu that answers.

## Decision

1. **A table, not a tree.** `MenuText.controlOf(id)` says which entries
   are a setting and how: a slider (brightness, volume), a switch (Wi-Fi,
   Bluetooth, Do not disturb, Night light, Keep awake, Microphone mute) or
   a choice (Power mode). It is pure and tested; every other entry is a
   plain row as before.
2. **The row is the control, live.** While searching, such a row shows
   `ResultControl` where its hint was: the shell's line slider with its
   value in rolling tabular figures, the shell's switch, or the segmented
   choice of the power modes this machine has, in the Battery panel's
   words (`Battery.modeOptions(Status.hasPerformance)`: no Performance
   where the profile daemon has none).
   The row is named for what it sets ("Brightness", not "Display").
   The pointer works the control only: a tap on it never runs the row's
   entry (the row's tap handler sees taps on handler-based parts, such as
   the slider's speaker, and lets those inside the control go,
   `MenuText.rowTapActs`), and the switch and the choice take no focus on
   a click (`takesFocus: false`), so the search field keeps the keys:
   typing goes on, Escape closes, Shift+Enter opens the panel.
3. **One place for values.** `LiveSettings` (a singleton) reads and
   writes the services the bar and panels already hold: Status (fed by
   `simurvan status --watch`), Pipewire, Bluetooth and Toggles. Reading a
   value starts nothing; the row and its keys use the same functions. A
   control the machine cannot move (no backlight, no Wi-Fi device, no
   adapter, no power profiles, no microphone) is not offered; the row
   stays plain (`MenuText.controlAvailable`, pure and tested). Moving
   the volume unmutes a muted output, and the slider's speaker mutes it,
   as on the Sound tile.
4. **Keys, asked first.** `MenuText.controlKey` decides before the walk
   between the menu's places (`keyOwner`): Left and Right step a slider by
   5 whole points (brightness stops at 5%, the backlight writer's own
   floor, `backlight::FLOOR`, so the row never shows a value the screen
   will not take) or a choice by one option, never round the end; from the search field
   only with the caret at the end of the words and nothing selected, so
   the arrows still edit them; never with Shift, which selects text
   (2026-12-24, after review on #363). A slider reads left to right in every language; a choice as
   drawn, mirrored right to left. Enter flips a switch; Shift+Enter opens
   the setting's panel by its name in the table (Night light: Display,
   Do not disturb: Notifications, Microphone mute: Sound; Keep awake has
   none and the key does nothing), never through the entry's own action,
   which would flip a switch; Space flips a switch on the rows and types in the
   field. The Keys panel and `docs/KEYBINDINGS.md` list the three keys.
5. **A Power mode entry.** The power mode had no entry of its own; it
   gets `shell:powermode` (Enter opens the Battery panel, where it lives; `Menu.open`).

## Consequences

- The common settings change from the menu in two keys: a few letters,
  then an arrow or Enter.
- Undo for these changes is part 4 of the masterwork; plain-words
  commands ("brightness 40") are part 3 and will reuse `LiveSettings`.
- Persian and other names for the settings come with the translations
  (part 7); English words and the search of ADR 0303 find them now.
- Search time is unchanged: the controls are drawn only for the rows on
  screen and read values already in memory.
