# ADR 0303: The menu finds it in every language

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0188 (the Simurvan menu), ADR 0245 (its search index), ADR 0190 (keyboard layouts), ADR 0217 (no scattered letters crowding real matches)
- Changes files: `crates/simurvan-cli/src/menu_keys.rs` (new; `simurvan menu keys`), `crates/simurvan-cli/src/main.rs`, `shell/services/MenuText.js`, `shell/services/Menu.qml`, `shell/launcher/Launcher.qml`, `.github/workflows/ci.yml`; tests `tests/menu_search_test.sh` (new, in CI), `tests/shell_logic_test.sh`, the crate's unit tests; fixtures `tests/fixtures/menu-search/`

## Context

The menu searched an app's name in the user's language only, with a
little folding for Persian and Arabic. Saman (2026-12-24) asked that a
user find what they mean whatever language or script they type in and
whatever language the item is shown in, every language included: Firefox
shown in Arabic found by typing "firefox", or the reverse, and
"بهقثبخط", which is f-i-r-e-f-o-x typed with the Persian layout on.

## Decision

The work is split by how often it runs. Everything slow runs once, when
the list of apps changes, in Rust; a key only walks an index.

1. **Every name, every language.** `simurvan menu keys` reads every
   desktop entry the menu shows (the XDG data directories, ids as
   Quickshell gives them) and keeps every `Name`, `GenericName`,
   `Keywords` and `X-GNOME-FullName`, in every locale, as search keys for
   the app, each with its desktop-file escapes read (`\s` is a space) as
   the app list reads them. The row still shows the name in the user's
   language.
2. **One form per meaning.** Folding: compatibility forms decomposed
   (NFKD), lower case, optional marks dropped (Latin, Greek and Cyrillic
   accents, Hebrew points, Arabic vowel marks; never a vowel sign that is
   part of its letter, as in Devanagari or the Japanese voicing marks),
   composed again (NFC), letters people type for one another as one (the
   Arabic and Persian yeh and kaf, alef with or without hamza, teh marbuta
   and heh, Hebrew final forms, the Greek final sigma), the digits of
   every script as ASCII digits, the zero-width non-joiner as a space and
   tatweel gone. The rule is in Rust and in `MenuText.js`, written twice
   on purpose (the shell has no Rust at query time); the search test
   holds the two to each other over every name in the fixtures. Digits
   are every Unicode decimal digit (category Nd, Unicode 17): a table of
   the 68 runs NFKD leaves alone, read by whole code points (Adlam and
   the other scripts past U+FFFF too); the search test holds the table to
   Unicode and the Rust copy to the JavaScript one. The
   highlight's map folds in the same pieces search does (a letter and a
   mark that compose fold together), so a match found is a match lit.
3. **Any script in Latin letters, and its sound.** Every name is also
   kept in Latin letters (`any_ascii`, which covers every script Unicode
   has) and as a sound skeleton: the consonants, the first letter kept, an
   opening vowel kept as `a` whichever vowel a script writes, and the
   letters scripts write for one another as one (b and v, s and z, c, k
   and q), so "فایرفاکس", "faierfox" and "firefox" are all `frfks`,
   "اوبسیدین", "обсидиан", "אובסידיאן" and "obsidian" are all `absdn`, and
   "وای فای" meets "Wi-Fi". A letter with no Latin letters of its own (the
   Arabic, Persian and Hebrew alef) opening a word reads as its vowel.
   None of this knows any app: it is how every name is read, so an app
   the user installs with only an English name is found the same way. The query side reads typed letters in Latin by a table
   the same run writes: every letter of every keyboard layout and of every
   app's names.
4. **The keys that were pressed.** For every layout of xkeyboard-config
   whose letters are not Latin, the run writes which US key each letter
   is on, and at which level (the symbols files read with their
   includes, `any` keeping what an include put there; keysym names from
   xkbcommon's own table via `xkeysym`, plus the names it gives no value
   of their own, such as `Arabic_heh`, in `keysym_aliases.txt`, made from
   xkbcommon's header by the awk line at its top; never a hand-made list
   of letters). Letters are kept as typed, not folded: ؤ and و are two
   keys. A query in such letters is also read as the keys pressed and
   matched against Latin names; Latin letters typed while one of the
   user's own layouts was meant are read back into that layout's
   unshifted letters. The user's own layouts are read first, each as
   they type with it: a variant they chose (Persian phonetic) gets a table
   of its own, `layout(variant)`, written for the variants the shell
   passes (`--variant`), and the run is made again when their layouts
   change. A text read on another layout is also matched against the
   app's names in every language, so an app shown as فایرفاکس is still
   found by the keys of "firefox". The row then
   says so, quietly, in its hint: "FA keys" for a layout of theirs,
   "Other layout" for any other (Russian and Macedonian put т on the same
   key, so naming one would be a guess).
5. **Ranking.** As typed first (the whole name, its start, a word's start,
   the names in other languages), then the Latin reading, then the keys
   read on another layout, then the sound; fuzzy letters in order only on
   the title as typed. These are three tiers, sorted before score and
   use: as typed, then Latin letters or another layout's keys, then
   sound. A later tier is only tried when no earlier one matched, so it
   costs nothing for an entry already found, and a heavy-use sound match
   (`net` sounding like Note) never passes a match as typed (Internet).
   Within a tier the weights in `MenuText.rank` and use order the rows,
   and the 45% cut (ADR 0217) is measured against the best of the same
   tier, so a strong sound hit never hides a weak hit as typed.
6. **When it runs.** The shell runs `simurvan menu keys` once at start and
   a moment after the apps change (once for a burst; a change that lands
   while a run writes is run once more after it, so the file always ends
   from the latest apps and variants), never on opening
   the menu or on a key, and reads the file it writes
   (`$XDG_CACHE_HOME/simurvan/menu-keys.json`, versioned). Without the
   file the search is what it was, plus the sound of the shell's own
   entries.

## Consequences

- An app is found by any of its names in any language and script, by its
  name in Latin letters, by its sound, and by text typed on the wrong
  layout.
- Search stays inside its budget: the index grows when the apps change;
  a key walks it as before (`tests/menu_perf_test.sh`, and the corpus
  test's own timing).
- The shell's own entries (panels, switches) have English titles only
  until the menu's strings are translated (part 7 of the menu work); they
  are already found by sound and by keys.
- Folding is written twice; the test fails when the two disagree.

## Tests

`tests/menu_search_test.sh` builds the keys file from
`tests/fixtures/menu-search` and the system's xkeyboard-config, then
checks a corpus of typed text against the expected first result across
12 scripts and the keyboard layouts of Persian, Arabic, Russian,
Ukrainian, Greek, Hebrew and Thai, that Rust and JavaScript fold every
fixture name alike, and the search's 95th percentile over a 500-entry
index (1.2 to 1.7 ms on the sandbox, measured; the budget is 4 ms). On
`tests/menu_perf_test.sh`'s own index the 95th percentile went from 0.29
ms to 0.36 ms on the same machine, inside its gate. The crate's unit
tests cover folding, Latin letters, sound, desktop entries, ids, the
symbols reader (includes, `any`, levels, aliases).
