# 0330. Every emoji, in your words

- Status: proposed (2026-12-26)
- Date: 2026-12-26

## Context

People type emoji every day, and a desktop without a way to find one
sends them to a web page to copy it. The pickers there tend to be
lists in English only: a person who thinks "cat" in Persian or German has
to know the English name, and the list is often older than the font, so
it offers emoji the font draws as boxes, or lacks the new ones the font
has. Most also put the emoji on the clipboard, so the link or command the
person had copied is gone.

The data a good picker needs is already on the system or one package away:
Unicode's emoji list (`emoji-test.txt`, the unicode-emoji package), with
every emoji's group, English name and skin tones, and the CLDR annotations
(unicode-cldr-annotations), the words for each emoji in about 160
languages. Both are updated with Unicode, by the distribution.

## Decision

**A tab of the menu.** Emoji is the menu's third tab, after Clipboard, its
own page as Clipboard is (shell/launcher/EmojiView.qml). SUPER+. opens it
(`menu:emoji`). Quiet by design: the search, one dot in it for the skin
tone, a row of the groups each shown by its own first emoji and faint until
it is the group in view, the emoji large in a ten-column grid, and one line
for the one chosen (its name, and the word it was found by).

**Alone by their keys.** SUPER+V and SUPER+. open Clipboard and Emoji
alone: the same card without the strip of tabs and without the menu
around them (`Ui.menuAlone`, set by the IPC's `menu clipboard` and
`menu emoji`). The same key again closes it, Esc closes it, and Ctrl+Tab
does not move to other tabs. Opened from the menu, they are its tabs as
before. A copied picture is shown whole in the middle of Clipboard's pane,
with room around it and never larger than it is, drawn at the screen's
pixels.

**The system's data, read once.** `simurvan emoji index` reads
`/usr/share/unicode/emoji/emoji-test.txt` and the annotations of English
and of the person's languages from
`/usr/share/unicode/cldr/common/annotations`, and prints one line of JSON:
the groups (the Component group, tones and hair alone, left out), each
fully-qualified emoji in Unicode's order with its English name, its five
tones when every one is listed, and its words. The person's languages are
the languages of their keyboard layouts (`--layout`, given by the shell:
`ir` is Persian, `de` German, the table in emoji.rs for the codes that are
not their language's) and of the locale. Only the emoji the font draws are
offered: every code point but the joiner and the emoji selector must be in
Noto Color Emoji's character set (`fc-list --format %{charset}`). The
shell reads the index the first time the tab opens, again after the
layouts change, and searches it itself (shell/services/EmojiLogic.js).

**Search in your words.** The query and every word are folded the same way
(case, accents, Arabic vowel marks, the Arabic and Persian forms of yeh,
kaf, heh and alef, the half space). A whole name ranks first, then a name's
start, then a word's, then anywhere in a word (three letters or more).
When an emoji was found by a word that is not its name, the line under the
grid says that word, so a person searching in their own language sees why.

**Typed, not copied.** Enter types the emoji into the window in front:
the menu closes, and a moment later `wtype` types it, so what the person
had copied stays on the clipboard. Shift+Enter copies it (through the
clipboard service, so it is in the history). A click types it.

**Kept.** The skin tone (Ctrl+1 to Ctrl+6, or the dot) and the 24 used
lately are kept in `~/.local/state/simurvan/emoji.json`; used lately is
the first part of the grid when there is any.

**Packages.** unicode-emoji, unicode-cldr-annotations and wtype join
BASE_TOOLS (not base.txt until the aarch64 lock carries them, ADR 0224).
Without the list the tab says the list is not installed.

## Consequences

- The tab grows with Unicode and CLDR updates; nothing is bundled.
- Mixed-tone emoji (two people, two tones) are not in the grid; their
  one-tone forms are, through the tone.
- Typing goes through the virtual keyboard protocol, which Hyprland
  supports; an app that ignores virtual keyboards does not get the emoji
  (Shift+Enter copies it instead).
- Not included: emoji shortcodes (no system source), finding an emoji by
  letters typed in the wrong keyboard layout.
