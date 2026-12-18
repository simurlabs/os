# ADR 0236: The Yaru icon theme, our own package and the desktop's default

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0015, 0038, 0049 and 0235 (Simurvan's own packages in the [simurvan] repository, taken or built by the ISO, installed in step 9), ADR 0017 (the aarch64 copy), ADR 0222 (the base set), ADR 0233 (what comes on the medium)
- Changes: one more own package, `yaru-icon-theme`, built, published, put on the medium and installed in step 9 like `simurvan-nvim`, carrying GTK's and GSettings' default that names it; the session names it for the Simurvan desktop shell where it is installed

## Context

Saman (2026-12-18, stage 4 of the plan he approved): the Yaru icon theme
as the desktop's icons, packaged by us, with Adwaita as the fallback, in
Nautilus and in the menu's apps.

Until now nothing named an icon theme. GTK apps took GTK's default,
Adwaita, and the Simurvan desktop shell took whatever Qt's platform theme
gave it, with no Adwaita behind it.

The pinned snapshot's repositories do not carry the Yaru icon theme, so it
cannot come from the snapshot's pacstrap like the essential apps of ADR
0233.

## Decision

1. **Our own package, from the upstream release.**
   `packaging/yaru-icon-theme/PKGBUILD` builds the upstream release
   tarball of tag `27.04.0` (the newest release tag on 2026-12-18, tagged
   2026-11-23), checked by its SHA-256
   `81001ff7dd1e6cd992f3b5db393e56993377d852e95d3538660ddeedd430a58a`.
   The upstream address names another system's organisation, so it is
   written once, as the recipe's `url`, and allowed by that exact text in
   `tests/no_foreign_os_names_test.sh`.

2. **The icons alone.** Meson builds the icons component; gnome-shell,
   gtksourceview, metacity, sounds and sessions are off, and every other
   component and flavour is off by default in that tag's
   `meson_options.txt`. One exception: the icons component reads the GTK
   component's colour definitions while it is configured
   (`icons/meson.build`, `gtk_yaru_colors_defs`) and stops without them,
   so `gtk` is configured too. What it builds of GTK is not packaged:
   `package()` installs into a staging root and takes `usr/share/icons`
   alone, the two flavours `Yaru` and `Yaru-dark` (no accent colours).
   Nothing is trimmed from them for size.

3. **Adwaita behind it.** The theme's own `index.theme` inherits hicolor
   alone. Ours inherits `Adwaita,hicolor`, and the package depends on
   `adwaita-icon-theme` and `hicolor-icon-theme`, so a name Yaru lacks
   is Adwaita's. GTK 3 looks in Adwaita after any theme on its own
   (gtkicontheme.c, gtk-3-24), but GTK 4, which Nautilus is, looks only in
   the theme, what it inherits and hicolor (gtk-4-24), and so does Qt (the
   shell): without this line both would skip Adwaita. `package()` stops
   if upstream's line changes, so the recipe is read again rather than
   silently left inheriting hicolor.

4. **The default, everywhere it is read, and only where the theme is.**
   - `/etc/xdg/gtk-3.0/settings.ini` and `/etc/xdg/gtk-4.0/settings.ini`:
     `gtk-icon-theme-name=Yaru`, read after GTK's own
     `/usr/share/gtk-*/settings.ini`, which names Adwaita (GTK reads that
     one, then `/etc/gtk-*`, then `$XDG_CONFIG_DIRS`, then the person's,
     each later one winning: gtksettings.c, gtk-3-24 and gtk-4-24); kept
     as edited on upgrade (`backup`);
   - `/usr/share/glib-2.0/schemas/90_simurvan.gschema.override`:
     `org.gnome.desktop.interface icon-theme='Yaru'`, the key GTK reads
     on Wayland (itself or through the settings portal) and Nautilus with
     it; glib2's pacman hook compiles it;
   - `QS_ICON_THEME=Yaru` in the session's environment
     (`system/usr/share/simurvan/hypr/env.lua`), which Quickshell reads
     at start: the menu's apps grid, its search and the bar's windows.

   The first two are installed by `yaru-icon-theme` itself
   (`packaging/yaru-icon-theme/settings.ini` and
   `90_simurvan.gschema.override`), not by the simurvan package, and the
   session sets the third only when `/usr/share/icons/Yaru/index.theme`
   is there. The plan put them in `system/`; there they would reach every
   machine with the next simurvan, including one installed before this,
   which has no Yaru, and GTK 4 given a theme it cannot find looks in
   hicolor alone: Nautilus would lose Adwaita's icons. With the theme,
   they name it only where it is. A person's own setting wins over each:
   `gsettings set`, `~/.config/gtk-*/settings.ini`.

5. **Wired like `simurvan-nvim` (ADR 0235).**
   `build-packages.sh --yaru-icon-theme` (and `--only yaru-icon-theme`);
   the Packages workflow builds it only when its version is not published
   and `publish-github.sh` keeps a published file (makepkg stamps the
   build's time, so a rebuild is other bytes); `iso/build.sh` takes the
   published file or builds it (cache `SIMURVAN_YARU_CACHE` in ISO E2E)
   and stops without one; `iso/make-image.sh` installs it into the system
   image and checks it is there; the install's step 9 installs it from the
   medium in the same transaction as simurvan and runs `pacman -Qkk
   yaru-icon-theme`.

6. **Not in `baseline.rs`.** The base set (ADR 0222) is what pacstrap
   installs from the snapshot and what `simurvan update` holds machines
   to; a name there that the snapshot lacks would stop the image's
   pacstrap. The plan said to add it there; like `simurvan-nvim`, it
   comes from the medium's own packages instead, so a new install has it
   with no network.

7. **x86_64 only.** Its files are the same on every architecture, but an
   `arch=(any)` recipe is one the aarch64 copy builds too
   (`build-aarch64.sh`, `aarch64-snapshot.sh roots` read every `any`
   recipe): its dependencies would become that copy's roots, and four of
   them (meson, sassc, glib2-devel, adwaita-icon-theme; checked with
   `aarch64-snapshot.sh roots` and the recipe set to `any`) are not in
   `packaging/aarch64.lock`, so the copy's closure check would fail until
   a new lock. As it is, the roots are unchanged. That copy carries no GTK, Nautilus, Adwaita or
   Quickshell to use the icons yet. Moving it to `any` is one line once
   it does.

8. **Licence.** The icon assets are CC BY-SA 4.0 (upstream README,
   "Copying or Reusing"; `icons/LICENSE_CCBYSA`); its scripts are GPL-3.0
   and none of them is packaged. The recipe says `CC-BY-SA-4.0` and
   installs the licence and `icons/AUTHORS` (the attribution) in
   `/usr/share/licenses/yaru-icon-theme/`.

## Consequences

- A new x86_64 install shows the Yaru icons in Nautilus, GTK apps and the
  shell's menu from the first login, with no network. Installed size
  about 42 MiB (44,319,749 bytes: 5,537 files and 6,253 links), which ADR
  0233's bound and the release ISO's 8 GiB cap take without change.
- A machine installed before this keeps its icons, Adwaita in GTK and
  what it had in the shell, until `sudo pacman -S yaru-icon-theme`: the
  base set does not name it, and no default names Yaru there.
- aarch64 has no Yaru and no default naming it: as before.
- The cursor stays Adwaita (`XCURSOR_THEME`, GSettings `cursor-theme`).
- A new upstream release is a reviewed pin move: tag and SHA-256
  together, the options checked against its `meson_options.txt`;
  `tests/icon_theme_test.sh` builds it and checks the result.

## Tests

- `tests/icon_theme_test.sh` (CI, ci.yml): the pin, licence, dependencies
  and wiring; the defaults name Yaru, are the package's (none in the
  simurvan package), and nothing names another icon theme; `env.lua`,
  run by Lua, sets `QS_ICON_THEME=Yaru` with the theme there and nothing
  without it;
  the override compiled with the real `org.gnome.desktop.interface`
  schema and read back as `'Yaru'`; the tarball checked by its SHA-256
  and built by the recipe's own `build()` and `package()`; the icons
  alone, no dangling link, the licence; `Inherits=Adwaita,hicolor`; the
  lookup chain Yaru, Adwaita, hicolor; the icons the shell's menu and
  Nautilus use found in Yaru, and a name only Adwaita has found through
  Yaru in Adwaita; the installed size.
- `steps.rs`: `step_9_installs_and_checks_the_yaru_icon_theme_from_the_medium`;
  `tests/iso_test.sh` (the image's lists, the ISO build, the cache, the
  Packages workflow and the publish); the ISO E2E guest checks the
  package is installed and that saman's GSettings reads `'Yaru'`.
- Previews by eye: the menu's apps grid in the preview compositor with
  the package's icons (see the pull request).

Not checked: a makepkg build in the pinned snapshot's root (the test runs
the recipe's functions with the host's meson), the ISO E2E itself, and the
icons on a real screen or in a real session.
