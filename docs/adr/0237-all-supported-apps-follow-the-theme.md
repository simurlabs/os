# ADR 0237: All supported apps follow the theme

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0064 and 0080 (the theme, applied at each login, written only where its text changed), ADR 0137 (a config of the person's own takes the generated file in), ADR 0219 and 0220 (the terminal and its bashrc), ADR 0222 (the base set), ADR 0231 (ten themes), ADR 0233 (the essential apps on the medium), ADR 0235 (Neovim's colours from the theme)
- Changes: twelve more render targets (nineteen in all); `simurvan theme apply` writes them, places seven configs of the person's own from skel, sets GSettings and tells a running btop; imv's and LazyDocker's one config is Simurvan's only while it starts with the generated header; the session sets `QT_QPA_PLATFORMTHEME=qt6ct` where qt6ct is installed, and the Install section's Qt apps bring qt6ct; the bashrc hands fzf, LazyGit and bat their files; Chromium's new profiles start on the GTK theme; `adw-gtk-theme` is an essential app on `x86_64`

## Context

Saman (2026-12-18, stage 5 of the plan he approved): every app follows
the theme; later that day, in his words, "all supported apps follow the
theme", every one of them. Until now the theme reached the desktop's own parts (the
compositor, the shell, the terminal, the launcher, notifications, the
lock screen) and Neovim. Nautilus, the calculator, Papers and the other
GTK 4 apps drew libadwaita's own light colours whatever the theme; Disks
and the other GTK 3 apps drew Adwaita's; btop, bat, fzf, LazyGit, mpv and
imv drew their own defaults, some of them unreadable on a light theme, and
so did the apps of the Install section (ADR 0234).

## Decision

1. **Twelve more targets**, rendered by `crates/simurvan-theme/src/apps.rs`
   from the theme's tokens, each in its app's own format (the last five
   are described under "All supported apps" below):

   | Target | File (config home unless said) | Taken in by |
   |---|---|---|
   | `gtk4` | `gtk-4.0/simurvan-theme.css`: libadwaita's colour variables (window, view, header bar, sidebar, card, dialog, popover, accent, destructive, success, warning, error) inside `@media (prefers-color-scheme: <the theme's own>)`, and the windows' corners from `window_rounding` | `gtk-4.0/gtk.css` (`@import`) |
   | `gtk3` | `themes/Simurvan/gtk-3.0/gtk.css` under the **data home**: adw-gtk3 (or adw-gtk3-dark) imported, its named colours set | GSettings `gtk-theme` |
   | `btop` | `btop/themes/simurvan.theme` | `btop/btop.conf` (`color_theme`) |
   | `bat` | `bat/themes/simurvan.tmTheme`, with Neovim's syntax colours (ADR 0235) | `BAT_THEME`, from the bashrc |
   | `fzf` | `simurvan/fzf-theme` | `FZF_DEFAULT_OPTS_FILE`, from the bashrc |
   | `lazygit` | `simurvan/lazygit-theme.yml` | `LG_CONFIG_FILE`, from the bashrc |
   | `mpv` | `mpv/simurvan-theme.conf` (colours quoted: `#` starts a comment) | `mpv/mpv.conf` (`include`) |
   | `imv` | `imv/config`, the whole of imv's one config | imv itself (Simurvan's while it starts with the generated header) |
   | `lazydocker` | `lazydocker/config.yml`, the whole of LazyDocker's one config | LazyDocker itself (the same rule) |
   | `zed` | `zed/themes/simurvan.json`: the theme family `Simurvan` | `zed/settings.json` (`"theme": "Simurvan"`) |
   | `qt` | `qt6ct/colors/simurvan.conf`: the Qt palette, every role | `qt6ct/qt6ct.conf` (`custom_palette`, `color_scheme_path`), through `QT_QPA_PLATFORMTHEME=qt6ct` |
   | `qutebrowser` | `qutebrowser/simurvan-theme.py` | `qutebrowser/config.py` (`config.source`) |

   Depth is libadwaita's: the content (`view`) is the theme's colour
   farthest from its text, the window the other; bars and sidebars are
   `raised`; cards, dialogs and popovers stand out from the window. GTK 4's
   file holds the theme's own variant only: a dark theme's colours in a
   light scheme would be light text on light bars, so there libadwaita
   keeps its own.

2. **Readable, checked.** Every text colour each app draws, on the
   background it draws it on, is one more pair `simurvan theme check`
   holds to WCAG AA (4.5:1): over a hundred more per theme, for every
   theme and every Appearance accent. Where the accent does not read on
   the selection (`accent_soft`), text on the selection is the theme's
   text instead. All ten themes pass.

3. **`simurvan theme apply` writes nineteen files**, the same way as the
   seven before (ADR 0080: only where the text changed, a changed file
   kept as `.bak`, recorded in `theme-applied`), GTK 3's under the data
   home, where GTK finds a theme.

4. **Seven configs of the person's own** (ADR 0137's rule):
   `gtk-4.0/gtk.css`, `btop/btop.conf`, `mpv/mpv.conf`,
   `qt6ct/qt6ct.conf`, `zed/settings.json`, `qutebrowser/config.py` and
   Code's `Code - OSS/User/settings.json` are placed from skel when
   missing, each taking the generated file in (Code's: following dark and
   light), and never written after. One the person already has is left as
   it is; when it does not take the file in, `theme apply` says so once,
   with the line to add, on the run that first records that app's file
   (Code's is never said: it takes no file in).

5. **GSettings, for the account's own home only.** `color-scheme` is
   `prefer-dark` or `prefer-light` (the theme's variant) and `gtk-theme`
   is `Simurvan` when the current one is a plain one (Adwaita, adw-gtk3,
   or unset); a GTK theme the person chose is kept and said. When GTK 3's
   file changed and the theme already was Simurvan, it is set to adw-gtk3
   and back, which makes running GTK 3 apps read it again. Written only
   when the files are in the home `/etc/passwd` gives the account (a test,
   a screenshot or another person's home never changes this account's
   settings), and only when a GTK file was written or first recorded.

6. **libadwaita through the settings portal.** libadwaita takes dark or
   light from the portal's `org.freedesktop.appearance color-scheme`,
   which xdg-desktop-portal-gtk (already in the base set) answers from
   GSettings; Hyprland's `hyprland-portals.conf` hands Settings to it.
   Running libadwaita apps switch dark and light at once; the exact
   colours of a new theme reach an app when it starts again (GTK reads
   `gtk.css` at start).

7. **The terminal's apps.** Simurvan's bashrc exports
   `FZF_DEFAULT_OPTS_FILE`, `LG_CONFIG_FILE` and `BAT_THEME` unless the
   person set them. LazyGit reads the theme's file first and the person's
   own `lazygit/config.yml` after it, so theirs wins. bat finds a theme
   only in its cache: `bat cache --build` runs in the background when the
   theme's file is newer than the last build or bat is not the version
   that built it (one build at a time, `flock`), recorded in
   `simurvan/bat-cache` in the state home, and `BAT_THEME` is set only
   while the cache holds the theme, so bat never warns. Checked at every
   prompt with the shell's own tests. An account that has never logged
   in to the desktop (SSH only) has no theme files: it takes Sunset's,
   which the package ships in `/usr/share/simurvan/themes/apps/<theme>/`
   for all ten themes. btop is told to read its theme again (`SIGUSR2`,
   only a btop of this account that catches it).

8. **Chromium.** `/usr/lib/chromium/initial_preferences` sets
   `extensions.theme.system_theme` to GTK for every new profile, so a new
   profile draws with the GTK theme (Simurvan's GTK 3 theme, its colours).
   An existing profile keeps its choice (Settings, Appearance). Not the
   `BrowserThemeColor` policy: a policy needs root to change and shows
   "managed by your organisation".

9. **`adw-gtk-theme` is an essential app** (`APPS_X86_64`, 31 to 32;
   about 2 MiB installed, in the pinned snapshot as 6.5-1): GTK 3's theme
   is drawn over it. As part of the base set (ADR 0222), a machine
   installed before this gets it with its next `simurvan update`.

10. **Not themed here.** eza, fastfetch, `ls` and every other terminal
    tool that uses the terminal's sixteen colours: they are already the
    theme's (foot's palette). `x86_64` only for what needs the essential
    apps (aarch64's copy has neither the apps nor adw-gtk-theme).

## All supported apps

Saman, 2026-12-18 23:28: every app Simurvan supports follows the theme,
the essential apps (`APPS_X86_64`, with the base set's) and the Install
section's catalogue (`apps.json`): the theme's exact colours wherever the
app takes colours from a file or a setting Simurvan can provide without
patching the app; dark or light where it cannot. Nothing here patches an
app or changes a file an app's package owns. App by app:

| App | Follows | How, and how a config of the person's own is kept |
|---|---|---|
| Nautilus, the calculator, Papers, satty, Epiphany (libadwaita) | exact colours | `gtk-4.0/gtk.css` (above); dark and light live through the settings portal |
| Disks, Xournal++ and the other GTK 3 apps | exact colours | the GTK 3 theme `Simurvan` over adw-gtk3 (above) |
| LibreOffice | exact colours, through GTK 3 | its GTK 3 look, LibreOffice's own choice where GTK 3 is; not checked which look it picks on this desktop |
| Chromium | the GTK theme, new profiles | (above) |
| btop, bat, fzf, LazyGit, mpv, Neovim | exact colours | (above; ADR 0235) |
| eza, fastfetch, `ls`, the other terminal tools | the terminal's colours | foot's palette, the theme's |
| imv | exact colours | `imv/config` |
| LazyDocker (Docker) | the terminal's colours, chosen per theme | `lazydocker/config.yml` |
| Zed | exact colours | `zed/themes/simurvan.json`, `zed/settings.json` |
| qutebrowser | exact colours, pages dark or light | `qutebrowser/simurvan-theme.py`, `qutebrowser/config.py` |
| Qt apps (Telegram, OBS, Krita, Kdenlive, qutebrowser's dialogs) | the Qt palette where the app draws with it | qt6ct |
| Code | dark or light | `window.autoDetectColorScheme` |
| Firefox, Tor Browser, Signal, Obsidian | dark or light | their own default follows the system |
| GIMP, Discord | dark or light, when the person chooses it | a setting of theirs Simurvan cannot place |
| Vivaldi | its pages dark or light; its window not yet | Vivaldi's bug on Linux (below) |
| Inkscape, DBeaver | the GTK 3 theme where they draw GTK's widgets | their own theme settings come over it; not checked |
| Audacity, Blender | their own look | they draw their own themes |

1. **imv** reads one config, the first of `$imv_config`,
   `$XDG_CONFIG_HOME/imv/config`, `~/.config/imv/config`, `~/.imv_config`,
   `~/.imv/config`, `/usr/local/etc/imv_config`, `/etc/imv_config` that
   exists (imv's `get_config_path`), and its format has no include. Two
   ways were weighed: `imv_config` set by the session to a generated file
   would hide a config of the person's own, which imv would then never
   read; so the generated file is `~/.config/imv/config` itself, with an
   ownership rule written in its first lines. Simurvan writes it only while
   it is missing, empty, starts with its generated header or is what
   Simurvan last wrote (on record); any other text is the person's: never
   written, kept through every theme change, and said once ("imv reads
   only that file, so it does not follow the theme"). The file sets
   `background` (the theme's base), `overlay_text_color`,
   `overlay_background_color` and `overlay_background_alpha = ff`: an
   opaque overlay, so its text is checked at AA on its own colour.
2. **LazyDocker** reads one `config.yml` (in `$CONFIG_DIR`, else
   `~/.config/jesseduffield/lazydocker` when that exists, else
   `~/.config/lazydocker`) and makes an empty one when there is none. It
   has no list of files as LazyGit has (`LG_CONFIG_FILE`), and
   `CONFIG_DIR` is too general a name to export from the bashrc, so its
   file follows imv's rule, an empty file counting as missing. Its colours
   are names only (`GetGocuiAttribute`: the eight terminal colours, bold,
   reverse, underline; no `#RRGGBB`, unlike LazyGit), so the file chooses,
   per theme, the terminal colour nearest the accent that reads at AA on
   the background for the active border and the options, and the one
   nearest the selection under the text for the selected line, else the
   text and background swapped (`reverse`). The terminal draws them in the
   theme's colours (foot's palette); in another terminal they are that
   terminal's. A `~/.config/jesseduffield/lazydocker` of the person's own
   is LazyDocker's choice and is left alone.
3. **Zed** reads theme families from `~/.config/zed/themes`. The file is
   one family, `Simurvan`, with one theme of the theme's own appearance
   (dark or light), its keys only those of Zed's published theme schema
   (v0.2.0): the window, panels, tabs, editor, terminal (the theme's
   sixteen colours), status colours, and the syntax in Neovim's colours
   (ADR 0235). JSON has no comments, so the family's `author` says it is
   generated. `zed/settings.json` is placed from skel when there is none
   (`"theme": "Simurvan"`) and is the person's after; Zed's theme picker
   writes there too.
4. **Qt apps** through qt6ct: `qt6ct/colors/simurvan.conf` is the whole
   Qt palette (all 22 roles, active, inactive and disabled), from the same
   roles as GTK's; `qt6ct/qt6ct.conf` is placed from skel when there is
   none (`custom_palette=true`, `color_scheme_path`, the Fusion style).
   The session (`hypr/env.lua`) sets `QT_QPA_PLATFORMTHEME=qt6ct` only
   where qt6ct's plugin is installed (a platform theme Qt cannot find is a
   warning in every Qt app), and the Install section's Qt apps (Krita,
   OBS, Kdenlive, qutebrowser, Telegram; all Qt 6, so no qt5ct) bring
   `qt6ct` (0.11 in the pinned snapshot); removing one keeps it while
   another has it. The Simurvan desktop shell is a Qt program too: it
   draws only `theme.json`'s colours and uses no Qt palette or Qt Quick
   Controls, so the palette changes nothing in it. qt6ct reads its
   settings again when `~/.config/qt6ct` changes, not its `colors/`, so a
   new theme's palette reaches a Qt app when it starts again. Which apps
   draw with the palette: Fusion's widgets and dialogs, qutebrowser's
   dialogs, OBS's "System" theme, and Telegram's dark or light (it reads
   Qt's colour scheme, else the palette's lightness, as it starts). Krita
   and Kdenlive draw colour themes of their own, chosen in their Settings,
   over the palette, and OBS's default theme is its own: those keep their
   own look unless the person chooses the system one there. Not checked:
   any of these apps themselves.
5. **qutebrowser**: `config.py` is placed from skel when there is none:
   it loads `autoconfig.yml` (what `:set` saves, as qutebrowser does
   without a `config.py`) and then sources `simurvan-theme.py`, the
   theme's colours for the status bar, tabs, completion, hints, messages,
   prompts, downloads, key hints and menus, and
   `colors.webpage.preferred_color_scheme` set to the theme's dark or
   light, so pages that follow it do. A `config.py` of the person's own
   that does not source the file is said once.
6. **Code** (Code - OSS): a colour theme of Simurvan's would be an
   extension, and current Code loads only the extensions listed in its
   `extensions.json`: a folder placed in its extensions folder is taken in
   only when that list does not exist yet (Code's first start), and not
   after, so reaching everyone would mean writing Code's own record of
   installed extensions. Not solid; Code follows dark and light instead: `Code - OSS/User/settings.json` is placed from skel when there
   is none with `window.autoDetectColorScheme: true` (Code's own dark and
   light themes, by the system's preference, which Electron reads from the
   settings portal). One of the person's own is never said.
7. **Dark or light by their own defaults** (nothing placed): Firefox and
   Tor Browser (the default theme follows the system's dark or light;
   Tor Browser's fingerprinting protection shows pages light), Signal
   (its theme "System" is the default), Obsidian (its help: the colour
   scheme adapts to the operating system by default). Telegram: automatic
   night mode is on by default since 5.7.4 (above).
8. **Dark or light when the person chooses it** (a setting Simurvan cannot
   or should not place): GIMP 3.2 has a "System" colour scheme
   (Preferences, Theme) that follows the portal, but defaults to dark,
   and the setting lives in `gimprc`, a file GIMP writes itself, so
   nothing is placed; Vivaldi has a theme schedule that follows the
   operating system (Settings, Themes), but on Linux its window does not
   follow it (Vivaldi's bug VB-129862); Discord's "Sync with computer" is
   a setting of the person's Discord account, kept by Discord.
9. **Their own look**: Audacity and Blender draw themes of their own
   instead of the toolkit's; Inkscape and DBeaver draw GTK 3's widgets
   (so the GTK 3 theme) with theme settings of their own over them. Each
   offers its own choice of themes.

Readable: every text colour of imv, LazyDocker, Zed, the Qt palette and
qutebrowser, on the background it is drawn on, is one more pair
`simurvan theme check` holds to AA; all ten themes pass.

Not checked, for the apps added here: imv on Wayland (`imv-wayland`; the
test draws `imv-x11`), Zed, Code, qutebrowser, Telegram, OBS, Krita,
Kdenlive, Firefox, Tor Browser, Signal, Obsidian, GIMP, Vivaldi and
Discord themselves drawing; Zed reading the file (only its schema is
checked); LibreOffice's choice of look; any of it in a real session or
on hardware.

## Consequences

- From the first login of a new install, Nautilus, the calculator, Disks,
  Papers and the other GTK apps, btop, bat, fzf, LazyGit, mpv and imv draw
  the theme's colours, and so do LazyDocker, Zed, qutebrowser and the Qt
  apps' palette once installed; a new theme from Appearance reaches them:
  at once for dark and light in running libadwaita apps, the terminal's
  apps and btop; on the next start for the exact colours of a GTK 4 app,
  imv, LazyDocker, Zed, qutebrowser and a Qt app.
- An existing machine gets the files at its next login after the update,
  and Chromium profiles made before keep their own look.
- Someone who keeps their own `gtk.css`, `btop.conf`, `mpv.conf`,
  `qt6ct.conf`, Zed or Code `settings.json`, qutebrowser `config.py`, imv
  or LazyDocker config, `LG_CONFIG_FILE`, `FZF_DEFAULT_OPTS_FILE` or
  `BAT_THEME` keeps them.

## Tests

- `crates/simurvan-theme`: every target renders for all ten themes; every
  pair at AA for every theme and accent; formats (CSS comments, XML
  escapes, quoted mpv colours).
- `crates/simurvan-cli`: the nineteen files and their homes; the placed
  configs, never written again, said once (Code's never); imv's and
  LazyDocker's one config: the person's own never written and said once,
  an empty one written, an edited one of Simurvan's written at the next
  theme change with the edit kept; GSettings only for the own home, a
  chosen GTK theme kept, the toggle; btop told only when it catches
  `SIGUSR2`; every Qt app in the catalogue brings qt6ct, kept while
  another needs it.
- `tests/theme_apps_test.sh` (CI, Arch): GTK 4's and GTK 3's own CSS
  parsers take all ten themes' files; libadwaita under a display draws a
  dark and a light theme's colours through the placed `gtk.css`, only in
  the theme's own scheme, taking the scheme through the settings portal
  and following a change while it runs; btop, fzf and LazyGit in a
  pseudo-terminal draw each theme's colours, bat colours code from its
  cache with Neovim's colours, mpv reads its file with no unknown option;
  planted broken files and missing imports are caught; imv (`imv-x11`
  under a 24-bit display) draws a dark and a light theme's background,
  overlay and overlay text from its config, and a config of the person's
  own is kept, said once and read; LazyDocker in a terminal draws its
  active border in each theme's chosen colour (its own green told apart),
  writes over its own empty file, and refuses a broken YAML; Zed's family
  for all ten themes passes Zed's schema (fetched from zed.dev) with no
  key the schema lacks; a PyQt6 app under the offscreen platform gets
  each theme's palette through qt6ct and the placed `qt6ct.conf` (without
  qt6ct, another theme's palette, or a `qt6ct.conf` without the palette:
  caught); the session sets `QT_QPA_PLATFORMTHEME` only where qt6ct is;
  qutebrowser's placed `config.py` with each theme's file sets only
  options in qutebrowser's own option list, each a value its own type
  takes (an unknown option and a broken colour caught); the placed Zed
  and Code settings parse; the bashrc's variables, the person's kept, the
  shipped fallback, bat's cache built in the background; the package
  ships every theme's app files and Chromium's initial preferences.
- `tests/theme_login_test.sh`: nineteen files at setup and every login,
  GTK 3's under the data home, the placed configs kept as the person
  left them.
- `tests/e2e/iso-guest.sh`: nineteen files on record, GSettings'
  `color-scheme` and `gtk-theme` for the installed account, GTK and imv
  files the theme's, the Qt, Zed and qutebrowser configs placed,
  adw-gtk-theme installed, Chromium's initial preferences.

Not checked: a real session on hardware; Chromium switching its look
live after a theme change.
