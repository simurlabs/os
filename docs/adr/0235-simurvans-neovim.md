# ADR 0235: Simurvan's Neovim, offline from the first start, coloured by the theme

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0028 (one home for Simurvan's files; Neovim is a default app), ADR 0064 and 0080 (generated theme files, applied at each login), ADR 0233 (the essential apps on the medium: the editor's language servers, formatters and linters), ADR 0234 (Install, in the Simurvan menu: each language brings its server and debugger)
- Changes: `simurvan theme render` gains `nvim`; `simurvan theme apply` writes seven files, not six, and recolours running Neovims; `simurvan theme check` covers the editor's pairs; the install's step 9 installs one more own package

## Context

Saman (2026-12-18): Neovim with our own configuration, its colours
following the theme, working offline, and better than the other
configurations he compared it with: a starter template with one file-tree
extra and borrowed colour schemes, no language support of its own, and
tools downloaded on the first start. Ours has to beat that on each point:
whole with no network, a language ready as soon as it is installed,
colours made from our own themes, and a theme change seen in the editor
at once.

## Decision

1. **A system default, never the person's files.** The config is
   `/etc/xdg/nvim/init.lua` (found through `$XDG_CONFIG_DIRS`), which
   loads `/usr/share/simurvan/nvim` (`lua/simurvan/*`, `colors/`,
   `themes/`). Neovim reads it only while there is no
   `~/.config/nvim/init.lua` (or `init.vim`): a config of one's own always
   wins, and nothing here ever writes to the home folder. The config is
   part of the `simurvan` package (`system/`); `packaging/stage.sh`
   renders `nvim/themes/<theme>.lua` for all ten themes, used until the
   person's first `simurvan theme apply` (Sunset, the default theme, when
   nothing was applied yet).

2. **The plugins are a pinned package of our own.** `simurvan-nvim`
   (`packaging/simurvan-nvim/PKGBUILD`, built by `nvim-pack.sh`) vendors
   blink.cmp, conform, nvim-lint, nvim-dap with dap-ui and nvim-nio,
   neotest with neotest-python and plenary, diffview, fzf-lua, oil,
   which-key, gitsigns, nvim-treesitter, mini.icons and friendly-snippets,
   each a release tag where the project tags releases, else an exact
   commit, each checked by its SHA-256. The tree-sitter parsers no package
   of the pinned snapshot's repositories has (Go, TypeScript and TSX,
   JSON, YAML, TOML, HTML, CSS, C++, Zig, Ruby, Java, Kotlin, PHP, C#,
   Elixir and HEEx, Dockerfile, Make, CMake, Git's files, diff, regex,
   printf, LuaDoc, JSDoc) are compiled into it at the revisions the pinned
   nvim-treesitter's queries are written for; the repositories' own
   parsers (Bash, Python, JavaScript, Rust, and those that come with
   neovim) and `neovim-lspconfig` are its dependencies. A pin moves by
   changing its source and SHA-256 together; `tests/nvim_test.sh` fetches
   and checks every source.

3. **Loaded when needed.** Every plugin is under `pack/simurvan/opt`,
   never `start`: `simurvan.lazy` adds one the first time a key, a
   command, a file type or the first insert needs it, its dependencies
   first. At startup only the options, keys, colours, statusline and
   start screen run. A plugin that is missing is said once and the editor
   goes on; nothing is ever downloaded (there is no plugin manager that
   could, and no Mason).

4. **Languages from the system's packages only.** `simurvan.languages`
   lists each language's file types, parsers, servers, formatters,
   linters and debugger, and each is used only when its program is
   installed. The essential ones are on every x86_64 machine (ADR 0233;
   `python-debugpy` joins them here, so Python debugs out of the box);
   the rest come with the language from the Install section (ADR 0234),
   which now also brings the HTML and CSS servers and ESLint with Node,
   gofumpt and golangci-lint with Go, ktlint with Kotlin, and the
   Dockerfile server with Docker. `:checkhealth simurvan` says, language
   by language, what is there and which Install entry brings the rest.
   Formatting on save (conform), lint (nvim-lint), the debugger with its
   UI wired to LLDB, Delve and debugpy when present, tests (neotest),
   diffview, LazyGit in a float, fzf-lua, oil and which-key are set up.

5. **Colours from the theme.** `simurvan theme render nvim` writes a Lua
   colour scheme from the theme's tokens: the editor's own groups,
   tree-sitter and LSP semantic groups, diagnostics, git signs, the
   plugins' groups and the statusline. `simurvan theme apply` writes it
   to `~/.config/simurvan/nvim-theme.lua` (not under `nvim/`: a folder
   there would be a config of the person's own and turn this one off),
   recorded like the six other theme files (ADR 0080).

6. **A theme change reaches the running editor.** When `theme apply`
   wrote the Neovim file, each Neovim server socket in `$XDG_RUNTIME_DIR`
   (`nvim.*`) is asked over Neovim's own msgpack-RPC to load the colour
   scheme again, only where `simurvan` is the scheme in use, so a scheme
   of the person's own is kept. A socket nobody listens on is skipped; one
   that does not answer within 2 s is named in a warning.

7. **AA covers the editor.** `simurvan theme check` (WCAG AA, 4.5:1)
   checks every highlight group that draws text on the background it is
   drawn on, text in a selection and in a search match included, for all
   ten themes.

8. **The Persian layout in Normal mode.** `langmap` maps each letter of
   the standard Persian layout to the Latin letter on the same key (Shift
   where the Persian letter is one character) and the Persian digits to
   counts, with `langremap` off, so the keys and the mappings work
   without switching the layout.

9. **A start screen of our own.** The Simurgh in half blocks, the first
   actions each a key, the projects `simurvan project list` gives and the
   recent files, numbered, and how long the config took to set up.

10. **Wired like the other own packages, x86_64 only.**
    `build-packages.sh --simurvan-nvim` (and `--only simurvan-nvim`); the
    Packages workflow builds it only when its version is not published,
    and `publish-github.sh` keeps a published file (its compiled parsers
    are not known to be the same bytes twice); `iso/build.sh` takes the
    published file or builds it (cache `SIMURVAN_NVIM_CACHE` in ISO E2E);
    `iso/make-image.sh` installs it into the system image and checks it;
    the install's step 9 installs it from the medium and runs `pacman
    -Qkk simurvan-nvim`. It is built for x86_64 only, as greetd, Plymouth
    and Hyprland are: the aarch64 copy (ADR 0017) carries neither neovim
    nor neovim-lspconfig nor the tree-sitter packages it depends on, so
    there is nothing to build it against or install it with there yet.

## Consequences

- A new x86_64 install opens Neovim whole, coloured like the desktop,
  with no network, and every language added from the menu is ready in
  the editor the next time a file of it is opened.
- A machine installed before this does not get `simurvan-nvim` by
  itself: `sudo pacman -S simurvan-nvim` adds it (the base set of ADR
  0222 does not name it). Without it the config still loads, says the
  plugins are missing and works as plain Neovim with the colours.
- A snapshot move that changes neovim does not raise `simurvan-nvim`'s
  pkgrel by itself (`move-snapshot.sh` follows Qt, Hyprland, Plymouth
  and greetd only): `tests/nvim_test.sh` on the new snapshot is what
  shows whether the parsers and plugins still load.

## Tests

- `tests/nvim_test.sh SIMURVAN` (CI, ci.yml): every source fetched and
  checked, the parsers compiled and the package laid out by its own
  script, then a headless Neovim with no network (its own network
  namespace where unshare can make one, and a guard on every program and
  address it uses): the config loads with no error, every plugin and
  parser loads, each theme's scheme loads and reads at AA, `theme apply`
  recolours a running Neovim, lua-language-server attaches to a Lua
  file, the langmap maps, the start screen draws.
- `simurvan-theme` unit tests (the render and its pairs) and
  `simurvan theme check`; `simurvan-cli` (`theme_apply`, `nvim_live`);
  `tests/theme_login_test.sh` (seven files); `steps.rs`
  (`step_9_installs_and_checks_simurvans_neovim_beside_simurvan`);
  `tests/iso_test.sh`, `tests/handoff_patches_test.sh`,
  `tests/shell_install_test.sh`; the ISO E2E install job checks the
  package and the seven theme records.

Not checked: the editor on a real screen, a real session's theme switch
from the Appearance page, and a build of the package by makepkg in the
pinned snapshot's root (the test lays it out with the same script).
