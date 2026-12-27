# ADR 0342: The pickers, and one Esc

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0255 (the menu by the keys), ADR 0329 (Clipboard), ADR 0330 (Emoji), ADR 0341 (the Shelf)
- Changes: `shell/launcher/SymbolsView.qml` (new), `shell/launcher/Launcher.qml` (the picker tabs, Symbols, Tab between the pickers, Ctrl+1 to Ctrl+4, Esc), `shell/services/MenuText.js` (`tabs`, `pickers`, `nextPicker`, `tabOfDigit`, `keyOwner`, `keys`), `shell/services/Menu.qml`, `shell/services/Emoji.qml` (`typeText`, `copyText`), `shell/shell.qml`, the pages' keys (`ClipboardView`, `EmojiView`, `InstallView`, `KeyboardView`, `DefaultsView`, `AppearanceView`), `system/usr/share/simurvan/actions.json` (`menu:symbols`), `docs/KEYBINDINGS.md`, tests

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
   opens alone too.
2. **Symbols.** One grid in four rows: the marks Persian writing needs
   (half-space, guillemets, the Persian comma, semicolon and question
   mark, percent, the decimal and thousands separators, rial, tatweel,
   the right-to-left mark), arrows, punctuation, maths and signs. An
   invisible mark shows its short name. Enter types it into the window in
   front, Shift+Enter copies it, the line under the grid names it. A mark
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
   tab. In a picker, back is away. On Keyboard, Delete alone removes a
   layout.

## Consequences

- The menu has four tabs; the Keys panel and `docs/KEYBINDINGS.md` say
  what Esc, Backspace, Ctrl+1–4 and Tab in a picker do.
- Clearing the words takes Backspace (or Ctrl+A, then Backspace); Esc no
  longer does.
