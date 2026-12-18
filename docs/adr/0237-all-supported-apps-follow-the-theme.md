# ADR 0237: Every app follows the theme

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0064 and 0080 (the theme, applied at each login, written only where its text changed), ADR 0137 (a config of the person's own takes the generated file in), ADR 0219 and 0220 (the terminal and its bashrc), ADR 0222 (the base set), ADR 0231 (ten themes), ADR 0233 (the essential apps on the medium), ADR 0235 (Neovim's colours from the theme)
- Changes: seven more render targets (fourteen in all); `simurvan theme apply` writes them, places three configs of the person's own from skel, sets GSettings and tells a running btop; the bashrc hands fzf, LazyGit and bat their files; Chromium's new profiles start on the GTK theme; `adw-gtk-theme` is an essential app on `x86_64`

## Context

Saman (2026-12-18, stage 5 of the plan he approved): every app follows
the theme. Until now the theme reached the desktop's own parts (the
compositor, the shell, the terminal, the launcher, notifications, the
lock screen) and Neovim. Nautilus, the calculator, Disks and the other
GTK 4 apps drew libadwaita's own light colours whatever the theme; the
GTK 3 apps drew Adwaita's; btop, bat, fzf, LazyGit and mpv drew their own
defaults, some of them unreadable on a light theme.

## Decision

1. **Seven more targets**, rendered by `crates/simurvan-theme/src/apps.rs`
   from the theme's tokens, each in its app's own format:

   | Target | File (config home unless said) | Taken in by |
   |---|---|---|
   | `gtk4` | `gtk-4.0/simurvan-theme.css`: libadwaita's colour variables (window, view, header bar, sidebar, card, dialog, popover, accent, destructive, success, warning, error) inside `@media (prefers-color-scheme: <the theme's own>)`, and the windows' corners from `window_rounding` | `gtk-4.0/gtk.css` (`@import`) |
   | `gtk3` | `themes/Simurvan/gtk-3.0/gtk.css` under the **data home**: adw-gtk3 (or adw-gtk3-dark) imported, its named colours set | GSettings `gtk-theme` |
   | `btop` | `btop/themes/simurvan.theme` | `btop/btop.conf` (`color_theme`) |
   | `bat` | `bat/themes/simurvan.tmTheme`, with Neovim's syntax colours (ADR 0235) | `BAT_THEME`, from the bashrc |
   | `fzf` | `simurvan/fzf-theme` | `FZF_DEFAULT_OPTS_FILE`, from the bashrc |
   | `lazygit` | `simurvan/lazygit-theme.yml` | `LG_CONFIG_FILE`, from the bashrc |
   | `mpv` | `mpv/simurvan-theme.conf` (colours quoted: `#` starts a comment) | `mpv/mpv.conf` (`include`) |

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

3. **`simurvan theme apply` writes fourteen files**, the same way as the
   seven before (ADR 0080: only where the text changed, a changed file
   kept as `.bak`, recorded in `theme-applied`), GTK 3's under the data
   home, where GTK finds a theme.

4. **Three configs of the person's own** (ADR 0137's rule):
   `gtk-4.0/gtk.css`, `btop/btop.conf` and `mpv/mpv.conf` are placed from
   skel when missing, each taking the generated file in, and never written
   after. One the person already has is left as it is; when it does not
   take the file in, `theme apply` says so once, with the line to add, on
   the run that first records that app's file.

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

10. **Not themed.** Qt apps (none themable in the base set); eza,
    fastfetch and `ls`, which use the terminal's sixteen colours, already
    the theme's; `x86_64` only for what needs the essential apps
    (aarch64's copy has neither the apps nor adw-gtk-theme).

## Consequences

- From the first login of a new install, Nautilus, the calculator, Disks,
  Papers and the other GTK apps, btop, bat, fzf, LazyGit and mpv draw the
  theme's colours, and a new theme from Appearance reaches them: at once
  for dark and light in running libadwaita apps, the terminal's apps and
  btop; on the next start for the exact colours of a GTK 4 app.
- An existing machine gets the files at its next login after the update,
  and Chromium profiles made before keep their own look.
- Someone who keeps their own `gtk.css`, `btop.conf`, `mpv.conf`,
  `LG_CONFIG_FILE`, `FZF_DEFAULT_OPTS_FILE` or `BAT_THEME` keeps them.

## Tests

- `crates/simurvan-theme`: every target renders for all ten themes; every
  pair at AA for every theme and accent; formats (CSS comments, XML
  escapes, quoted mpv colours).
- `crates/simurvan-cli`: the fourteen files and their homes; the placed
  configs, never written again, said once; GSettings only for the own
  home, a chosen GTK theme kept, the toggle; btop told only when it
  catches `SIGUSR2`.
- `tests/theme_apps_test.sh` (CI, Arch): GTK 4's and GTK 3's own CSS
  parsers take all ten themes' files; libadwaita under a display draws a
  dark and a light theme's colours through the placed `gtk.css`, only in
  the theme's own scheme, taking the scheme through the settings portal
  and following a change while it runs; btop, fzf and LazyGit in a
  pseudo-terminal draw each theme's colours, bat colours code from its
  cache with Neovim's colours, mpv reads its file with no unknown option;
  planted broken files and missing imports are caught; the bashrc's
  variables, the person's kept, the shipped fallback, bat's cache built in
  the background; the package ships every theme's app files and
  Chromium's initial preferences.
- `tests/theme_login_test.sh`: fourteen files at setup and every login,
  GTK 3's under the data home, the placed configs kept as the person
  left them.
- `tests/e2e/iso-guest.sh`: fourteen files on record, GSettings'
  `color-scheme` and `gtk-theme` for the installed account, GTK files the
  theme's, adw-gtk-theme installed, Chromium's initial preferences.

Not checked: a real session on hardware; Chromium switching its look
live after a theme change.
