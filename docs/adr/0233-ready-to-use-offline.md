# ADR 0233: The essential apps come on the medium

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0028 decisions 6 and 9 (the apps and the programmer's defaults), ADR 0222 (every machine is the same machine)
- Changes: ADR 0028 decision 9 (Chromium is on the medium for x86_64, not fetched at the first boot)

## Context

Saman (2026-12-18): before alpha 2 and the first tests on real machines,
the system should be ready to use straight after the install, with no
network. Only the essential apps are installed by default; languages,
other browsers, Docker, office and media apps are a choice in the
Simurvan menu (its Install section, its own ADR), simple to add and to
remove. The ISO may grow past 2 GiB: releases are to be published on
archive.org.

Until now Chromium came after the install (`simurvan-apps-online`, ADR
0028: it alone was 144 MiB, and with it the ISO went over 2 GiB), and
Neovim had no language server, formatter or Git window of its own.

## Decision

1. **`APPS_X86_64`** (`crates/simurvan-system/src/baseline.rs`), 29
   packages from Arch's repositories, each checked by name in `core.db`
   and `extra.db` of the pinned snapshot (2026/11/29), installed by every
   `x86_64` install and held by `simurvan update` like the rest of the
   base set (ADR 0222):
   - the browser: chromium;
   - the editor's companions, for what every machine has (Lua, shell,
     JSON, YAML, TOML, and Python, which the programmer's defaults
     install; Markdown is formatted by prettier): lazygit,
     tree-sitter-cli, lua-language-server, bash-language-server,
     vscode-json-languageserver, yaml-language-server, taplo-cli, stylua,
     prettier, shfmt, shellcheck, pyright, ruff;
   - the terminal: bat, eza, zoxide, fastfetch, tldr, man-db, unzip;
   - apps: mpv (video), imv (pictures), papers (PDF), gnome-calculator,
     satty (screenshots with notes), wf-recorder (screen recording),
     gnome-disk-utility;
   - the icons the terminal and the editor draw:
     ttf-nerd-fonts-symbols-mono, the symbols alone (under 3 MB) as a
     fallback beside JetBrains Mono.

   Left out to keep the system image within ADR 0090's bound (three times
   the live root; the first list came to 3621 and 3629 MiB against 3627):
   the patched JetBrains Mono Nerd family (232 MB of fonts) and marksman,
   Markdown's server, whose .NET runtime is about 90 MB.

   Not on aarch64 until its copy carries them (ADR 0017).

2. **Not installed by default**: the languages (Rust, Go, Node.js, C and
   C++, Java, ...), other browsers, Docker, office, media and messaging
   apps. They are the Install section's choices, each with its language
   server and debugger where it has one.

3. **`simurvan-apps-online`** finds Chromium installed on a new install
   and stands down; on a machine installed before, it still brings it.

## Consequences

- A new x86_64 install has a browser, an editor ready for the languages
  it already has, and the everyday apps before it ever sees a network.
- The ISO grows by about 250 MiB compressed (the fast ISO was 2146 MiB
  on f5569e0, 2486 MiB with the first list), under the fast ISO's 2900
  MiB. The release ISO's 2 GiB
  check (ADR 0045) is for a GitHub release file; moving releases to
  archive.org, and that check with them, is its own change.
- The install takes a little longer (more to unpack); CI's install
  budget (ADR 0051) measures it.
- Tested: x86_64's list has the apps and aarch64's does not; no language,
  Docker or office suite is installed by default.
