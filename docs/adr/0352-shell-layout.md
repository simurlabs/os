# ADR 0352: The shell's files, one folder per section

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0028 (one home for Simurvan files), ADR 0187 (every part of the bar opens its own panel), ADR 0217 (the Simurvan menu rebuilt)
- Changes: `shell/panels/` (one folder per page), `shell/launcher/` (one folder per menu page), `shell/panels/Panel.qml`, `shell/launcher/Launcher.qml`, `shell/shell.qml`, every moved file's imports, `tests/shell_layout_test.sh` (new), `.github/workflows/ci.yml`, tests and docs that name moved files

## Context

The shell grew page by page into a few flat folders. All sixteen panel
pages sat together in `shell/panels/pages/`; all fifteen menu views, rooms
and their helpers sat beside `Launcher.qml` in `shell/launcher/`; widgets
that only the Wi-Fi page draws sat among the shared ones in
`shell/components/`. Finding everything one section owns meant searching
three folders, and nothing said which files belonged together.

## Decision

1. **A panel page is a folder.** `shell/panels/<page>/<Page>Page.qml`,
   named by the page's `Ui.page` value: `about`, `battery`, `bluetooth`,
   `calendar`, `display`, `firmware`, `keyboard`, `keys`, `media`,
   `notifications`, `power`, `project`, `sound`, `time`, `updates`, `wifi`.
   The panel's one Loader builds
   `Qt.resolvedUrl(Ui.page + "/" + <Page> + "Page.qml")`. The folders sit at
   the same depth `pages/` did, so each page's `../../services/*.js` imports
   are unchanged. `shell/panels/` itself holds only `Panel.qml`.
2. **A widget one section alone draws lives in that section.** `WifiRow`,
   `BandChoice` and `SignInCard` move to `shell/panels/wifi/`, where the page
   finds them as same-folder types; they import `qs.components` for the
   shared pieces they use.
3. **A menu page is a folder.** `shell/launcher/<page>/`: `appearance/`
   (AppearanceView, ThemeRoom), `bar/` (BarView), `clipboard/`
   (ClipboardView, KindTile), `defaults/`, `emoji/`, `fonts/`, `install/`,
   `keyboard/`, `pointer/`, `symbols/`, `system/` (SystemView, SysListView,
   SystemRow, SystemLists.js, FingerprintRoom). `Launcher.qml` imports each
   page as `qs.launcher.<page>`; `shell.qml` imports `qs.launcher.appearance`
   and `qs.launcher.system` for the two rooms. Only `Launcher.qml` and
   `PickerKeys.qml` (the keys every picker shares) stay in
   `shell/launcher/`. No page folder imports `qs.launcher`, so the module
   graph has no cycle.
4. **What stays flat, and why.** `shell/components/` holds the widgets two
   or more sections draw; `shell/services/` holds the singletons every part
   reads. Both are one `import qs.components` / `import qs.services` away
   from every file (97 and 45 files import them); splitting either by domain
   would add an import to most files and turn a singleton's home into a
   choice, for no change a reader sees. `bar/` is one section (the bar and
   the windows it opens), `greeter/` and `signin/` are their own programs,
   `settings/` is the system layer of `bar.json` and `panels.json`
   (ADR 0028); none changes.
5. **A small manifest per section, read by tests only.** Each page folder
   holds `section.json`:

   ```json
   {"name": "wifi", "version": 1, "owner": "Simurvan",
    "entry": "WifiPage.qml", "description": "Wi-Fi: the network in use, ..."}
   ```

   `name` is the folder, `version` the manifest format (1), `owner` always
   `Simurvan`, `entry` the file the panel or menu builds, `description` one
   line under 120 characters. Nothing in the shell reads it: Quickshell does
   not load JSON on its own and the Loader already derives the entry from
   the page name, so it costs nothing at startup. It earns its place in
   `tests/shell_layout_test.sh`, which checks every section has one, that
   its name is its folder and that its entry exists; a page added without
   its folder and manifest fails CI.
6. **Every path resolves.** `tests/shell_layout_test.sh` reads every QML
   and JS file and checks each `qs.<dir>` import, relative import, Loader or
   image `source`, `Qt.resolvedUrl` and `shellPath` literal points to a file,
   that every shell type a file uses is in its own folder or one it imports,
   and that every `shell/...` path named by tests, CI, packaging, the system
   tree and the crates exists.
7. **History follows.** Every file moved with `git mv` in one commit with
   no content change, so `git log --follow` reads through it; reference
   updates are a separate commit.

## Consequences

- Everything a section owns is in one folder, with a line saying what it is.
- Adding a page is a folder with its page and its manifest; the layout test
  says what is missing.
- Startup does the same work: the same files load in the same order (the
  panel and menu pages are still built only when opened), and no file is
  read that was not read before.
- ADRs before this one name the old paths; they are records of their time
  and are left as written. The old to new paths are the rules above.

## Not checked

- Quickshell's start time before and after: no `qs` binary or Qt runtime
  was available where this was made, so no timing is claimed; the change
  adds no file read at startup.
- A live run of every panel and menu page after the move; the static
  checks above and the existing panel tests stand in for it.
