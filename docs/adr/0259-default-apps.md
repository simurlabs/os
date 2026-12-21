# ADR 0259: Default apps, one choice for every kind of file, link and key

- Status: proposed (2026-12-22)
- Date: 2026-12-22
- Builds on: ADR 0028 (the apps section, `simurvan.apps`), ADR 0219 (the terminal and Files open in the folder in front, `simurvan here`), ADR 0227 (Keyboard, a page inside the menu's card), ADR 0245 (the shell's own look and its speed budget), ADR 0255 (every part of the menu by keyboard), ADR 0258 (the Install page and its search)
- Changes: the menu's Settings (a new page, Default apps), `simurvan defaults` (new), the apps section (`hypr/apps.lua`), the menu's start of apps that run in a terminal, a project's first terminal, the System panel's terminal, the health check

## Context

Saman (2026-12-21 22:44), second of the menu's gaps: there was no way to
choose the web browser, the terminal or the app a kind of file opens in
without editing files. And the choice lived in two places that did not
agree: the keys ran the names written in `hypr/apps.lua` (foot,
Nautilus, Chromium, `foot -e nvim`), while files and links opened from
other apps followed `~/.config/mimeapps.list`, set once at first login.
Changing one did not change the other. Apps that run in a terminal
(Neovim, btop) started from the menu without one, since the shell's own
start ignores `Terminal=true`. He asked for it much more modern and
beautiful, the cleanest and most principled way, fast on every machine,
and every part complete.

## Decision

1. **One source of truth, the freedesktop one.** Every kind but the
   terminal is the MIME default in `~/.config/mimeapps.list`, which every
   app that opens a file or a link already reads. The terminal is the
   first entry of `~/.config/xdg-terminals.list`, the freedesktop list of
   terminals that other launchers read too. Simurvan keeps no file of its
   own for either, so nothing can disagree.
2. **The keys follow it.** `hypr/apps.lua` now says `simurvan defaults
   open terminal|files|browser|editor` instead of program names; that
   command reads the same two files when the key is pressed and starts the
   app in place of itself (one process, no shell). SUPER+Return still
   starts in the folder in front (`simurvan here`), SUPER+E still opens
   Files there. A person's `simurvan.apps.<key>` line in
   `~/.config/simurvan/apps.lua` still wins for that key only; Default
   apps says so on the kind's row.
3. **"Open in terminal" follows it.** An app whose desktop file says
   `Terminal=true` started from the menu goes through `simurvan defaults
   launch ID`, which opens it in the terminal chosen. A project's first
   terminal (`--dir`) and the System panel's terminals (Change password,
   Health check: `--title` and a command) do too. Each terminal is given
   the folder, the title and the command the way it takes them: its own
   `X-TerminalArg*` keys when its desktop file has them, else what the
   common terminals take, else `-e`; it is always started in the folder,
   so a terminal that takes no folder flag still opens there.
4. **The kinds.** Web browser, Terminal, Text editor, Files, Mail, PDF and
   documents, Images, Video, Music, Archives. Each kind has its MIME types
   (the browser: http, https, HTML, XHTML, about and unknown schemes; the
   editor: plain text and the common text formats; images: PNG, JPEG,
   GIF, WebP, SVG, and so on) and the few that make it (http, https and
   HTML for the browser; PDF for documents; PNG and JPEG for images).
5. **The candidates are the installed apps, never a list of ours.** An
   app is a candidate when its desktop file says it opens one of the
   types that make the kind (the TerminalEmulator category for the
   terminal; the editor and the file manager also need their category, so
   an office suite that opens text is not offered as an editor). Desktop
   files are read from every applications folder of the XDG data dirs,
   the person's first, with Flatpak's exports (the person's and the
   system's) added when the session's XDG_DATA_DIRS does not list them; a
   file hides one of the same ID further down, `Hidden=true` and a
   missing `TryExec` program leave an app out. The kind's own category
   ranks first, then the name.
6. **What opens a kind now** is found as the MIME applications spec says:
   the first installed app a mimeapps.list names, the person's files
   before the system's (a desktop's own `<desktop>-mimeapps.list` first);
   else an added association, else the first app that says it opens it.
   A file's removed associations apply to itself and the files below it,
   never to one above it, so a system's removal does not undo the
   person's own addition. The terminal: the person's list, the system's,
   then Simurvan's own terminal (foot), then the first installed; a
   terminal a list leaves out (a `-` line) is skipped by every line after
   it, every list below it and both fallbacks. A chosen app no longer installed is named, and the next one
   opens meanwhile; a kind whose types open in different apps is marked.
7. **Choosing writes every type of the kind**, not one: the types that
   make it always, and the kind's other types the app says it opens (the
   editor all of them: all text is text). Every other line of the file is
   kept, its order and comments too; the chosen app is taken out of the
   kind's Removed Associations; a desktop's own list of the person's that
   names the type is set too, or the choice would not take. The file is
   written beside itself and renamed over (through its links, however
   many, to the file they end at, so dotfiles kept in a repository stay
   linked), with its mode kept. A list that is there but cannot be read
   (not UTF-8, no permission) is never written over: the choice is
   refused with the reason and nothing changes. An app that is not a
   candidate for the kind is refused with the choices named. Choosing the
   app in use for a kind split between apps makes the kind whole.
8. **The page.** Settings, Default apps (searchable by default, browser,
   terminal, editor, files, mail, pdf, images, video, music, archives and
   more), inside the menu's card like Keyboard: one row a kind with its
   line icon, its name and the app that opens it now (its own icon and
   name, or "None installed"). Enter opens the kind's drawer under it:
   the installed apps, the one in use checked; Enter on another chooses
   it, the row says "Kept" once the files say so, and the choice shows at
   once before that. A kind with no app says so and offers "Find one to
   install", which opens the Install page searched for the kind (ADR
   0258); its Back comes back to Default apps. Keys as everywhere in the
   menu (ADR 0255): Up and Down (J, K, Tab) walk the rows and a drawer's
   apps, Enter or Space opens or chooses, Esc closes the drawer, then
   goes back. Drawn from the component kit (a new AppRow, the app's icon
   as AppMark draws it), square outer card, Inter/Vazirmatn with tabular
   figures, no monospace, no uppercase, no blur; it mirrors right to left.
9. **Speed.** The page is built only while open; the list is one
   `simurvan defaults list --json` call when it opens (a few milliseconds
   for hundreds of desktop files), stopped after five seconds; the last
   list read stays on screen; a list that could not be read (the call
   failed, was stopped or did not answer a list) is said with its reason
   and a Try again row, never left as "Reading"; a choice is a second
   call. No animation of
   its own: the row's answers are the kit's (Feel). Nothing runs at the
   shell's start.
10. **The health check** (`simurvan doctor`, as the person) warns when no
    installed app opens what the terminal, editor or Files key opens, notes
    a browser still to come (Chromium arrives with the first boot online),
    and lists the other kinds nothing opens yet as a note.

## Consequences

- One choice changes what a link, a file, a key and "open in terminal"
  open, with nothing to keep in step; other tools that write
  mimeapps.list (an app's own "make default") are seen at the next look.
- `simurvan defaults` is new: `list [--json]`, `set KIND APP`, `open KIND
  [--dir DIR] [--title T] [ARG...]`, `launch APP [ARG...]` (docs/CLI.md).
- The keys start through `simurvan`: one exec more than before, well
  under a frame.
- Not done here: per-desktop lists are written only when they already
  name the kind; GLib apps' own "open in terminal" follows the same list
  only through the separate xdg-terminal-exec tool when it is installed;
  the drawer lists apps, not their actions.

## Alternatives considered

- **A Simurvan file of defaults that writes mimeapps.list.** Two sources
  again: an app's own "make default" would be undone or disagree.
- **Setting one MIME type per kind** (as `xdg-mime default` does). The
  browser would open http links but not HTML files; video would follow
  MP4 but not MKV.
- **A fixed list of known apps.** It would miss whatever someone installs
  (a Flatpak, a new terminal) and name apps that are not there.
