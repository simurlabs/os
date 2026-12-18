# ADR 0234: Install, in the Simurvan menu

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0217 (the Simurvan menu, rebuilt), ADR 0195 (pages inside the menu), ADR 0233 (the essential apps on the medium), the update's `--add` (its lock, snapshot pair, health check and undo)
- Changes: the menu's groups (Install, between Tools and Update)

## Context

Saman (2026-12-18): only the essential apps are installed by default
(ADR 0233); languages, other browsers and the apps that complete a
machine are a choice, offered in the Simurvan menu in sections
(Languages, Browsers, ...), simple to add and to remove, and more
pleasant to use than any other desktop's.

## Decision

1. **The list** is `/usr/share/simurvan/apps.json`: seven sections
   (Languages, Browsers, Development, Office, Media,
   Messaging, Fonts) and 41 apps. Each app has a title, one line on what
   it is, and its packages, all from Arch's repositories. A language
   comes with its language server and debugger where Arch has them
   (Rust with rust-analyzer and LLDB, Go with gopls and Delve, Node with
   TypeScript and its server, Zig with zls, Ruby with Ruby LSP and
   RuboCop), so the editor is ready for it. No package of the base set
   is in the list, so Remove never takes something every machine has.

2. **`simurvan apps`**: `list [--json]` gives every app, whether it is
   installed and the installed size of the rest (one `pacman -Si`; left
   out, never guessed, when there is no synced database). `add ID...`
   installs through `simurvan update --add` (its lock, snapshot pair,
   health check and undo). `remove ID...` takes out the packages of
   those apps, less those another installed app or the base set has
   (Rust and C/C++ share LLDB), with `pacman -Rns` (snap-pac takes its
   snapshots). Both need root.

3. **Docker** replaces Podman's `docker` command when it is added
   (`podman-docker` is taken out first; Podman stays). Its socket is
   enabled, and the person who asked (`PKEXEC_UID`, `SUDO_USER`) joins
   the `docker` group, so `docker` works without sudo from the next
   login. Membership is root's power over the engine, the trade every
   Docker install makes. Removing Docker disables its socket first.

4. **The page.** The menu's ninth group, Install, lists the seven
   sections; each opens the Install page on itself (`menu:install:ID`),
   in the menu's own card. Sections on the left, each with how many of
   its apps are installed; the apps of the one chosen on the right, each
   a tile with its letters (its own mark where its name does not say it:
   C++, JS), its name, its size and one line on what it is, and one
   button: Install, Remove, or the work going on. One job at a time,
   through `pkexec`; under the list a line moves while it runs (still
   with reduced motion), the command's own last line beside it, then how
   it ended: installed, removed, no password given, or the command's
   reason. The list is read again after each job. Keys: Up and Down
   choose an app, Left and Right a section, Enter installs or removes,
   Esc goes back.

## Consequences

- A language, a browser, Docker or an office suite is two keys and a
  password away, with a snapshot before it and undo after.
- The list is data: adding an app is one entry in `apps.json`, checked
  by the tests.
- Tested: the list is whole and refuses a broken entry (an id twice, no
  section, no packages, a flag for a package, a package of the base
  set); add installs only what is missing and replaces Podman's
  `docker`; remove keeps what another installed app or the base set has;
  sizes are read from pacman and said plainly; the menu's group and its
  entries; every package on the pinned snapshot (`tests/shell_install_test.sh`,
  which fetches the snapshot's databases); the page reads and runs
  nothing itself.
- Not checked: a real install or removal from the page (pkexec, a real
  pacman), a real screen, a slow network.
