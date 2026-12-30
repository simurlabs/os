# ADR 0373: Install wears each app's own mark, bare, under the mark's licence

- Status: proposed (2026-12-30; Saman: "every icon must be its own app's; the Rust one is wrong; premium; no tile behind the icons, larger and sharp")
- Date: 2026-12-30
- Builds on: ADR 0234 and 0258 (Install), ADR 0346 (one light), ADR 0362 (Packages), ADR 0365 (the marks), ADR 0366 (AI), ADR 0372 (the menu flat and bare)
- Changes: `shell/assets/marks/simple-icons/` (eight marks), `shell/assets/marks/glyph/` (six glyphs no app wears any more, gone), `shell/assets/marks/NOTICE.md`, `shell/components/Marks.js` (made by `tools/marks.py`), `system/usr/share/simurvan/apps.json`, `shell/launcher/install/InstallView.qml`, `shell/components/Mark.qml` (a comment), `tests/install_games_test.sh`, `tests/install_ai_test.sh`

## Context

ADR 0365 took Simple Icons' marks only where the logo carried no licence
of its own, and drew a stand-in for the rest: a gear for Rust, a cup for
Java, a bolt for Zig, a gem for Ruby, a brush for GIMP, a nib for
Inkscape, goggles for Copilot CLI, and letters for PHP and Vivaldi. A
stand-in reads as some other app's icon; Saman named the Rust gear. Each
row also set its mark on a raised 34 px tile, which drew more than the
mark did.

## Decision

1. **Every app with a mark of its own wears it.** Rust, Zig, Ruby, PHP,
   Vivaldi, GIMP, Inkscape and GitHub Copilot take their marks from the
   same pinned Simple Icons release (16.42.0), unchanged. Each is
   redistributed under the licence Simple Icons records for it (CC BY-SA
   4.0, 3.0 or 2.5, CC BY 4.0, MIT), listed apart in `NOTICE.md` with its
   source, the CC legal code linked and the MIT licence in full with its
   copyright; the trademark stays its owner's and names the software,
   nothing more. A mark whose notice cannot be read from its source is
   not shipped: Java keeps its drawn cup (OpenJDK's Duke is BSD and its
   copyright line could not be read). Glyphs remain only for apps with no
   usable mark in that release (Java, Code, Valkey, Xournal++, the game
   tools, Codex), and letters only for the fonts. The six glyphs no app
   wears any more are removed.
2. **Bare and larger.** A row's mark stands with nothing behind it at
   24 px (was 19 on a 34 px tile), in the text's colour when lit and the
   subtext's at rest; a package's glyph the same at 22 px.
3. **One light, one cursor** (as ADR 0372 for the menu): a real pointer
   move over a row (`Ui.realMove`) makes it the chosen one, also a move
   inside it after the keys chose another, so Enter and the arrows go on
   from it; a row sliding under a still pointer is not chosen. Only the
   chosen row is lit: `chosen && (Ui.keysShown || hovered)`. When a
   row's button has the keys, they move to the chosen row's button with
   the choice, so Enter acts on the row that is lit. The section
   chosen in the rail and the tab chosen are the same soft glass
   (`Theme.cursorFill`), not a raised tone.

## Consequences

- Each row is recognised by its own mark at a glance.
- `NOTICE.md` is the one place each licence is stated; a new licensed mark
  must be listed there (`tests/install_games_test.sh`).
