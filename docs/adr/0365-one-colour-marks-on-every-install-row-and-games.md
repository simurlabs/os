# ADR 0365: One-colour marks on every Install row, and Games

- Status: proposed (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0234 (the Install section's list), ADR 0258 (the confirm sheet), ADR 0362 (Packages, the one-line package row), ADR 0240 (multilib on x86_64), ADR 0236 (own packages), ADR 0312 (the menu starts no program on open)
- Changes: `apps.json` (`icon`, `group`, `needs`, the Games section with `apart`), `simurvan apps list --json` (`drivers32`), `simurvan apps add` (adds the 32-bit drivers first), `shell/components/Mark.qml` and `Marks.js` (new), `shell/assets/marks/` (new), `tools/marks.py` (new), the Install page's rows and rail, `packaging/heroic-games-launcher/PKGBUILD` (new own package)

## Context

The second part of the Install rooms design Saman approved on
2026-12-29 at 02:49 (the `-mono` renders): every row of the Install page
is the app's own mark in one colour, its name and its state, with no
description line; Games follows the other sections after a gap, its apps
under the small heads Launchers, Emulators and Tools, with one line
saying that the first game also adds 32-bit graphics drivers.

Until now a list app's tile was two letters and its row two lines (the
name, then the size and what it is); only ADR 0362's package rows were
one line.

## Decision

1. **One row shape.** Every row of the page, list app, package, the
   32-bit switch and Installed by you, is one line, 48 px: a 34 px
   neutral tile with the mark at 19 px in the theme's text colour at
   85 %, the name, the button. No brand colour, no description line, no
   keyboard ring: the lit row is the soft fill, as the menu's other
   pages. What an app is stays in the search (its words are searched)
   and its packages in the confirm sheet. A small head is 30 px, a note
   36 px. An installed list app's button says ✓ Installed; it is taken
   out from Installed by you (its button there says Remove), never by a
   press on a button that says Installed.
2. **Marks, in this order.** `apps.json` gives each app an `icon`:
   - `mark:<slug>`: Simple Icons' monochrome path, from one pinned
     release (16.42.0), CC0-1.0. A logo for which Simple Icons records a
     licence of its own (CC BY, CC BY-SA, BSD: Rust, Ruby, Zig, PHP,
     OpenJDK, Vivaldi, GIMP, Inkscape) is not used, so nothing here needs
     attribution;
   - `symbolic:<app>`: the app's own symbolic icon (GNOME Web's,
     GPL-3.0-or-later like this repository), its opaque path with the
     file's transforms applied;
   - `glyph:<name>`: a glyph drawn for Simurvan from plain geometry on a
     24-unit grid, nothing traced or copied from an icon set;
   - `letters:<text>`, one to three, the last resort (PHP, Vivaldi, the
     four fonts).
   Each SVG is one plain `<path>` under `shell/assets/marks/`, its
   source and licence in `NOTICE.md`. `tools/marks.py` (standard library
   only) writes `shell/components/Marks.js`: each path with the box it
   covers and its fill rule; `Mark.qml` fits the drawing to that box,
   a wide one 12 % larger so it reads as heavy as a square one, and
   fills it with one colour. `tools/marks.py --check` fails when
   Marks.js is not what the SVGs make. A package keeps the one shared
   package glyph.
3. **Games, after a gap.** A section may be `apart`: the rail opens its
   gap above the first such section (Games) instead of above Packages.
   The rail's ten rows fit the page's 370 px at 34 px each. Games'
   apps carry a `group`; the page draws a small head where the group
   changes. Contents, all from Arch at the snapshot except Heroic:
   Launchers: Steam (multilib), Heroic, Lutris, Prism Launcher;
   Emulators: RetroArch with a set of its cores, Dolphin, PPSSPP,
   DeSmuME, mGBA, ScummVM; Tools: Wine with winetricks, MangoHud,
   GameMode (each with its lib32 part), Gamescope, GOverlay.
4. **The 32-bit drivers, from the machine's own.** An app may `need`
   `drivers32` (Steam, Heroic, Lutris, Wine). `simurvan apps add` then
   installs first the 32-bit counterpart of each 64-bit driver the
   machine has (mesa → lib32-mesa, vulkan-radeon → lib32-vulkan-radeon,
   vulkan-intel → lib32-vulkan-intel, nvidia-utils →
   lib32-nvidia-utils), in the same `simurvan update --add` (its lock,
   snapshot pair and undo). The drivers were chosen at install by the
   hardware table, so nothing is probed again and pacman never picks a
   lib32-vulkan-driver provider by itself. `simurvan apps list --json`
   says what would be added and for which graphics (`drivers32`), and
   the page says it in one line above Games ("The first game also adds
   32-bit graphics drivers for your AMD Radeon"); nothing when all are
   there. With `MULTILIB=off` the line says that these need 32-bit
   packages, which Packages turns on. Removing a game leaves the
   drivers: other programs may use them.
5. **Heroic, our package.** `packaging/heroic-games-launcher/PKGBUILD`
   repackages Heroic's upstream release 2.22.4 (GPL-3.0-only), pinned by
   tag and the SHA-256 upstream publishes, into [simurvan] through the
   Packages workflow like yay: `/opt/heroic`, `/usr/bin/heroic`, its own
   desktop entry, chrome-sandbox never setuid (Electron's namespace
   sandbox). Repackaged rather than rebuilt: a rebuild fetches the same
   Electron and store tools from npm and PyPI at build time, no better
   checked and far heavier. x86_64 only (ADR 0236). The Arch CI job
   builds it with `HEROIC_BUILD=1`.

## Left for later

- **Bottles, ProtonUp-Qt, PCSX2, RPCS3, melonDS, Cemu, Azahar, Ryujinx,
  xemu, Flycast, DOSBox Staging**: none is in Arch's repositories; each
  needs a recipe of ours. Bottles and ProtonUp-Qt need Python modules
  that are not in Arch either, and PCSX2 and RPCS3 are heavy builds, so
  they come one recipe at a time, each only once it builds and runs
  within the CI's time.
- **DuckStation** is no longer free to redistribute (CC BY-NC-ND): it
  belongs to the vendor lane (built on the machine from the vendor's
  file, pinned by checksum), the next part with AI.
- **The NVIDIA 580 legacy driver** has no 32-bit part in [simurvan-nonfree]
  yet (`lib32-nvidia-580xx-utils`); on such a machine only lib32-mesa is
  added.

## Note (review, 2026-12-29)

- **Games that run 32-bit programs are offered on x86_64 only.** aarch64
  has no `[multilib]` (ADR 0240 decision 3), and Heroic's recipe is
  `arch=(x86_64)`. An app in apps.json may carry `"arch"` (pacman's
  names; none, every machine); `simurvan apps` refuses a list where an
  app with `drivers32` or a `lib32-` package is not `["x86_64"]` alone,
  lists only the apps offered on the machine it runs on, sends the
  32-bit drivers line only when one of those needs it, and refuses to
  add an app not offered there. `tests/install_games_test.sh` checks that
  an app built from a recipe of ours that is `arch=(x86_64)` says so.
- **A wide mark keeps its edges.** A wide drawing is boosted 1.12 times;
  `Mark` is now as wide as the boosted drawing (`implicitWidth:
  Math.ceil(size * boost)`), centred on its tile, so the smoothing layer,
  which draws only inside the item, never cuts it.
- **tools/marks.py reads mixed curves as SVG does.** It reflects the last
  control point only for S after C or S and for T after Q or T (SVG 1.1,
  8.3.6 and 8.3.7); the test measures such paths against their known
  boxes. No shipped mark changes.

- **Steam takes the machine's own 32-bit Vulkan driver.** Steam needs
  `lib32-vulkan-driver`, which `lib32-mesa` does not provide. A second
  need, `vulkan32`, says so: adding Steam needs a 32-bit Vulkan driver
  there already (`lib32-vulkan-*`, `lib32-nvidia-utils`) or added with
  drivers32; where there is none (the NVIDIA 580 driver, whose 32-bit
  part is not built yet, or a machine with no Vulkan driver of its own),
  `simurvan apps add` refuses with that reason, which the page shows,
  and pacman never picks a provider. Wine, Lutris and Heroic need no
  Vulkan driver and are still added there.
- **The drivers line shows whenever a driver is added**, naming the
  graphics when there are any (lib32-mesa alone names none).
- **Games' small heads are plain** (Launchers, Emulators, Tools): small,
  strong, muted, never capitals or spaced letters (the menu's rule,
  `tests/menu_perf_test.sh`); `Mark` takes the icon layer exactly as
  every drawn icon does (ADR 0267, `tests/shell_icons_smooth_test.sh`),
  on an item that holds the drawing alone, so letters wider than the item
  (php in a wide font) are never cut.
- **Heroic depends on python.** Its Epic and GOG tools (legendary,
  gogdl) are Python zip apps and the release bundles no interpreter; the
  CI build checks their `python3` first line.
- **Games' Qt 6 apps bring qt6ct** (ADR 0237): Prism Launcher, RetroArch,
  Dolphin, and GOverlay (qt6pas). mGBA is Qt 5, which qt6ct does not
  theme, so it brings none.

## Consequences

- Every list row is shorter (48 px, was 60), so a section shows more at
  once; the rail's rows are 34 px (were 38).
- A new list app needs an `icon`; `simurvan apps` refuses a list with an
  unknown kind of icon or need, and `tests/install_games_test.sh` checks
  that every icon is drawn and every SVG is in NOTICE.md.
- Heroic is one more own package built when its version is not
  published.
