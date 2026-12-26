# 0329. What you copied

- Status: proposed (2026-12-26)
- Date: 2026-12-26

## Context

A Wayland clipboard holds one thing, and only while the program that
copied it runs. A person copies a link, then a command, then a colour, and
the link is gone; they close the browser and the command is gone with it.
KEYBINDINGS.md has listed SUPER+V for a clipboard history since the first
keys, marked planned.

A clipboard history is also the most private list on the computer: it sees
every password a person copies out of a password manager and every key a
developer pastes into a terminal. Most histories keep all of it, in a file,
in the clear. The ones that try mark only what a password manager flags
(`x-kde-passwordManagerHint`), so a key copied from a web page or a
terminal is written down like any word. They show every copy the same way,
as a line of text, so a colour, a link, a picture and a path look alike,
and the search finds only the words.

## Decision

**Where it lives.** A tab of the menu, Clipboard, between Apps and
Settings; SUPER+V opens the menu on it (`menu:clipboard` in actions.json,
so the keys list and the menu show the key bound). Like Install (ADR 0258),
the tab is its page: a search field with the keys, the pins, the list and,
beside it, the one chosen.

**Kept from the start.** The shell runs three `wl-paste --watch` from its
start (services/Clipboard.qml): words, pictures, and files a file manager
copied as a `text/uri-list` (kept with that type, so they go back as
files; words that only look like file links stay words). Each
copy goes through `simurvan clip capture`, which reads at most 1 MiB of
words or 32 MiB of a picture and prints one line of JSON:

- words, with what they are: a link, an address, a phone number, a colour
  (`#rgb`, `#rrggbb`, `rgb()`, `hsl()`), files (`file://` lines), code (a
  command or indented lines) or plain words;
- a picture, kept once under its own SHA-256 in
  `~/.local/state/simurvan/clipboard/images` (the folder 0700, the file
  0600), with its kind and size read from its own header (PNG, JPEG, GIF,
  WebP, BMP);
- `sensitive` when the program marked it (wl-paste's `CLIPBOARD_STATE`),
  which is never kept.

The history is in the shell, newest first, written whole to
`history.json` in the same folder a moment after a change. The same thing
copied again moves to the top, keeping its pin and the app it first came
from. Two hundred are kept, pins aside; the pictures the file no longer
names are taken away by `simurvan clip sweep` once it is saved.

**Keys are kept out of sight.** Words that look like a key are a `secret`:
the known shapes (GitHub, GitLab, OpenAI, Slack, AWS, Google and Hugging
Face tokens, a JSON Web Token, a PEM private key) or one long word whose
characters are as varied as a random key's (at least 24 of them, three
kinds of character, 3.5 bits of entropy each, and a change of kind at
least every third character, so a name like `simurvan_clipboard_history_v1`,
a commit hash or a path is not one). A secret is shown masked, is never
written to the file, cannot be pinned, is not found by its words, and
forgets itself after a minute, its row counting down. Ctrl+H shows it.
Pause stops both watchers until Resume, so nothing is read and no
picture is written while paused.

**Each copy says what it is.** A row's tile is a picture's own thumbnail,
a colour's swatch, or a glyph (a link, an address, a phone, code, files, a
key); its words are a link's place and path, the first of several files
and how many more, a picture's size, or the words on one line; then how
long ago (now, 4 min, 08:30, 23 Dec). Sections: Just now (five minutes),
Today, Yesterday, Earlier. Beside the list the one chosen is large: the
picture, the link's place and path, the colour as HEX, RGB and HSL, the
words as they are (code in the mono face), a key's warning. Under it where
it came from (the app in front when it was copied), when, and its size.

**Doing.** Enter pastes: the entry goes back on the clipboard (words
through wl-copy's standard input, never an argument; files as a
`text/uri-list`, so a file manager pastes the files), the menu closes, and
once its own wl-copy has set the clipboard (one wl-copy at a time, the
newest request waiting) Hyprland sends the window in front Ctrl+Shift+V when it is a terminal and
Ctrl+V otherwise (`hl.dsp.send_shortcut`). Shift+Enter only copies.
Alt+Enter opens a link in the browser, a picture or a file with its app,
an address in mail. Ctrl+P pins (nine, in the order pinned, each pasted
with Alt and its number). Delete forgets one; Shift+Delete twice forgets
everything but the pins. Typing searches every word in the words, the app
or a kind's name ("image", "link", "colour", "key"). Esc clears the words,
then goes back. Every action is a button too.

## Consequences

- SUPER+V is bound; the menu has a sixth tab.
- Copies are kept on disk for anyone who can read the person's home.
  Keys are not, and a password manager's copies never are.
- Paste presses keys in the window in front. A program that pastes with
  neither Ctrl+V nor Ctrl+Shift+V gets the entry on its clipboard and
  needs its own paste key.
- Not checked: a real session on hardware, a password manager's
  `CLIPBOARD_STATE=sensitive`, every terminal's paste key.
- Next: the Emoji tab (search, skin tone, recently used), which types its
  choice the same way.
