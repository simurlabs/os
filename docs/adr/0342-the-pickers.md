# ADR 0342: The pickers, and one Esc

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0255 (the menu by the keys), ADR 0329 (Clipboard), ADR 0330 (Emoji), ADR 0341 (the Shelf)
- Changes: `shell/launcher/SymbolsView.qml` and `shell/launcher/PickerKeys.qml` (new), `shell/launcher/Launcher.qml` (the picker tabs, Symbols, Tab between the pickers, Ctrl+1 to Ctrl+4, Esc), `shell/services/MenuText.js` (`tabs`, `pickers`, `nextPicker`, `tabOfDigit`, `keyOwner`, `keys`), `shell/services/Menu.qml`, `shell/services/Emoji.qml` (`typeText`, `copyText`), `shell/shell.qml`, the pages' keys (`ClipboardView`, `EmojiView`, `InstallView`, `KeyboardView`, `DefaultsView`, `AppearanceView`), `system/usr/share/simurvan/actions.json` (`menu:symbols`), `docs/KEYBINDINGS.md`, tests

## Context

Clipboard and Emoji were two tabs of the menu's strip and also opened
alone by their keys. In the strip they sat among Apps, Settings,
Install and Power: places to go, where they are things to pick and be
done with. The marks a keyboard does not show (the half-space, the
guillemets, an arrow, a dash) had no place at all.

Esc did three things by turns: cleared the words, stepped back, then
closed. Someone who pressed Esc to leave the menu had to press it up to
three times and watch which one it was doing.

## Decision

1. **Three pickers.** Clipboard, Emoji and Symbols are pickers: SUPER+V
   and SUPER+. open them alone, three quiet tabs over the card, and Tab
   and Shift+Tab (with or without Ctrl) go to the next one, round at the
   ends. The same key again closes. Found by the menu's search, a picker
   opens alone too. Tab is the window's shortcut while a picker is open
   (`PickerKeys`), taken before any part of the page sees it: a search
   field holding the keys would otherwise take Tab for its own focus
   chain and the key would never reach the card.
2. **Symbols.** One grid in four rows: the marks Persian writing needs
   (half-space, guillemets, the Persian comma, semicolon and question
   mark, percent, the decimal and thousands separators, rial, tatweel,
   the right-to-left mark), arrows, punctuation, maths and signs. An
   invisible mark shows its short name. Enter types it into the window in
   front, Shift+Enter copies it, the line under the grid names it. The
   grid scrolls in its own space above that line on a short screen, the
   chosen row kept in sight; each mark is a button a screen reader names
   and presses. A mark
   is never kept among the emoji used lately. Its Persian marks are
   escapes in the file (ADR 0190).
3. **The strip is places only.** Apps, Settings, Install, Power. Ctrl+1
   to Ctrl+4 choose one, from the search and from a page inside the card.
4. **Esc closes, from anywhere.** From the search, the rows, the strip,
   and every page, Esc closes the whole menu. Only a question asked over a
   page (Install's sheet, Clipboard's "forget all", Emoji's skin tones)
   takes Esc first, as it always does.
5. **Backspace is back, one level.** With words in a search it erases;
   with none it goes back one level: a drawer, then the page, then the
   tab (the Keyboard page's language search keeps Backspace for its
   words). The pages' key hints say Backspace is back and Esc closes. In a picker, back is away. On Keyboard, Delete alone removes a
   layout.

## Consequences

- The menu has four tabs; the Keys panel and `docs/KEYBINDINGS.md` say
  what Esc, Backspace, Ctrl+1–4 and Tab in a picker do.
- Clearing the words takes Backspace (or Ctrl+A, then Backspace); Esc no
  longer does.

## Note (2026-12-27): the Symbols reveal is laid out first

The Symbols grid brought the chosen row into sight on a later turn of the
event loop, which raced the grid's layout: in CI the last row sometimes
stayed hidden on a short screen (tests/pickers_keys_test.sh, #402). The
reveal now runs at once, calls the grid's `forceLayout()` before it reads
a row's place, and runs again when the space or the grid's height changes (a slow
machine lays the card and its fonts out after the keys), so the chosen
row stays in sight. The test checks the scroll at once and after the screen
gets shorter.
