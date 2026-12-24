<div align="center">

# Simurvan

**The system that remembers your work.**

A keyboard-first Linux desktop for developers, built on Arch Linux and Hyprland,
designed around one rule: *it never breaks.*

[Vision](docs/VISION.md) · [Architecture](docs/ARCHITECTURE.md) · [Roadmap](docs/ROADMAP.md) · [Keybindings](docs/KEYBINDINGS.md) · [فارسی](docs/fa/README.md)

</div>

> **Status: pre-alpha (phase 0 → 1).** Not ready for daily use. Test only in a
> virtual machine or on a spare disk.

## Simurvan desktop shell

The new desktop shell, built in [Quickshell](https://quickshell.org/). It arrives in alpha 2.

- The shell answers in glass: every row, tile, button and tab meets the pointer with the same soft glass tinted by your theme, one glass glides from row to row in every list, and the keyboard's place wears the accent so it never looks like the pointer, by [@itscallssh](https://github.com/itscallssh)
- Panels that come alive: a page arrives in layers within 150 ms (the answer first, then the readings, tools and list), changed numbers roll like an odometer, and sliders show their value over the knob while you drag, holding at 100% for a moment so full is easy to find; with reduced motion everything is simply there, by [@itscallssh](https://github.com/itscallssh)
- Every panel, calm and clear: Battery, Display, Sound, Wi-Fi and Bluetooth show only what you need, open on the bar's own icon drawn large, share one width so nothing jumps from one to the next, and are parted by fine hairlines, by [@itscallssh](https://github.com/itscallssh)
- The Battery panel at a glance: the percent with a slim charge bar, how long it lasts and until when, an exact history of 6 or 24 hours you can point at, drag or walk with the arrow keys (green with a bolt while charging), what it draws, its size in Wh, the last day's use and its health; charge to the limit, 100% once, or always 100%, by [@itscallssh](https://github.com/itscallssh)
- The Wi-Fi panel at a glance: how good the line is in plain words, signal, delay, down and up in one row, a real speed test that sizes itself to your line, each network drawn with the bar's fan, and forget the network in use with one click on its ✕, by [@itscallssh](https://github.com/itscallssh)
- The Sound panel: each app once however many sounds it plays, one slider for it with a soft live glow of its sound, devices as pills, and a ten-second microphone test on T that tells you "Sounds good", "Too loud" or "Say something", by [@itscallssh](https://github.com/itscallssh)
- The Bluetooth panel: each connected device as a card with its battery as a ring round its icon, saved and nearby devices as plain rows, and pairing that finally works with phones and other devices, the code asked in the panel with Pair and Cancel, by [@itscallssh](https://github.com/itscallssh)
- The Display panel: brightness in large type, night light, text size in whole and quarter steps, and the screens drawn only when you have two or more; every screen now runs at its native resolution and its fastest refresh rate by itself, so a 144 Hz panel no longer stays at 60 Hz, by [@itscallssh](https://github.com/itscallssh)
- Bar icons that say the state: Wi-Fi is a fan lit as far as the signal reaches, the speaker's waves light with the volume, the battery fills to the exact charge with a bolt on the charger, Bluetooth shows a dot when connected; all one size, smooth and sharp at every scale, by [@itscallssh](https://github.com/itscallssh)
- Sharp text everywhere: X11 apps no longer blur on a screen scaled by 1.25 or another fraction, and every font is smoothed in grayscale with light hinting, so no colour fringes, by [@itscallssh](https://github.com/itscallssh)
- A theme is a folder, and can grow from three colours: write a base, text and accent and Simurvan makes every other colour and the terminal's sixteen, each light or dark enough to read; a theme that could change an app's config is refused, saying why, by [@itscallssh](https://github.com/itscallssh)
- A calm, quick compositor: no glow or shadow round windows, no fullscreen freeze on Intel graphics, no screen blanking with VRR, easier-to-grab borders, and the pointer hidden while you type, by [@itscallssh](https://github.com/itscallssh)
- Bluetooth and the system tray now show on the bar, by [@itscallssh](https://github.com/itscallssh)
- Your laptop picks its power mode itself: performance on the charger, balanced on battery, power saver when the battery runs low; choose power saver, balanced or performance in Battery whenever you like, and your choice holds until you plug in or unplug, by [@itscallssh](https://github.com/itscallssh)
- Your apps' and services' data is never rolled back: databases, containers, virtual machines and anything else apps keep in /var/lib, /srv, /var/opt and /var/spool stay as they are when you roll back or an update is undone, while the system itself goes back; becomes its own subvolume so snapshots stay small, and `simurvan doctor` says if any is left behind, with one command to bring it in, by [@itscallssh](https://github.com/itscallssh)
- Choose your default apps in the menu (Settings, Default apps): the web browser, terminal, text editor, files, mail, PDF and documents, images, video, music and archives, each from the apps installed for it, with its icon; one choice sets every kind of file and link of it and what SUPER+Return and the other keys open, and a kind with nothing installed offers Install, by [@itscallssh](https://github.com/itscallssh)
- Install anything from the repositories in the menu: the Install tab searches every package of the official repositories and Simurvan's as you type, apps first, says what comes with it and how much it takes before it installs, with a snapshot and undo, and lists what you installed to remove it again, never Simurvan's own, by [@itscallssh](https://github.com/itscallssh)
- About shows the machine as it really is: every screen (built-in marked), every graphics card and which one shows the screens, processor sockets, cores and threads, the battery's health on a laptop, a virtual machine's hypervisor and other internal drives, in a square that its content fills evenly, by [@itscallssh](https://github.com/itscallssh)
- A new About room (SUPER+CTRL+O): Simurvan's own logo, sharp at any scale, the version, channel and build as the headline, memory, disk and uptime at a glance, then this computer and its software in two clear groups, every value read from the machine and one click to copy it all for a bug report, by [@itscallssh](https://github.com/itscallssh)
- The whole menu by keyboard: Tab walks the search, the results and the tabs (Settings, Install, Power), with one clear focus ring, and typing always searches; every key inside the menu is listed in the Keys panel (SUPER+/) and the keybindings guide, by [@itscallssh](https://github.com/itscallssh)
- Make every bar cell answer at once: a plain fill on hover, a tint and a line across the cell while its panel is open, one click from one panel to the next, tips that follow the pointer without waiting, and no stuck hover, cheap even with software rendering, by [@itscallssh](https://github.com/itscallssh)
- A new Display panel that draws your screens as they stand: drag one to arrange them, choose the main screen, turn one off, mirror one, and try it all for 15 seconds before you keep it, by [@itscallssh](https://github.com/itscallssh)
- In VMware, the screen now comes up at your monitor's own size instead of a stretched 1280x800, by [@itscallssh](https://github.com/itscallssh)
- Your own themes: `simurvan theme new` starts one in `~/.config/simurvan/themes`, and [docs/THEMES.md](docs/THEMES.md) shows how to send it in, by [@itscallssh](https://github.com/itscallssh)
- A Themes room on SUPER+SHIFT+T: try every theme on the whole desktop before you keep it, by [@itscallssh](https://github.com/itscallssh)
- A lock screen that is only the password field: your wallpaper blurred, one square card, a line that grows as you type, and the keyboard layout at its foot, by [@itscallssh](https://github.com/itscallssh)
- A choice in Appearance to draw the menu's and panels' edge like the windows' border (the accent at its width), by [@itscallssh](https://github.com/itscallssh)
- The menu and every panel edged by the theme's own 1 px hairline, by [@itscallssh](https://github.com/itscallssh)
- The bar, the on-screen levels and the notifications in the shell's own type, with no monospace and no lines around them, by [@itscallssh](https://github.com/itscallssh)
- Every panel in the same new look as the Simurvan menu: one surface, soft inner corners, a pill switch, and sliders that follow your hand, opening without a wait, by [@itscallssh](https://github.com/itscallssh)
- A new look for the Simurvan menu, our own: one square card with tabs, a greeting, your most used apps and live Wi-Fi, Sound and theme tiles, with search that answers as you type, by [@itscallssh](https://github.com/itscallssh)
### Headline features

- Add the night theme as the default: deep blue-black, parchment text, a saffron accent, by [@itscallssh](https://github.com/itscallssh)
- Make every corner square across the shell, with one knob for the window and panel border, by [@itscallssh](https://github.com/itscallssh)
- Start the lock screen again when it crashes, drawn the way the desktop draws, by [@itscallssh](https://github.com/itscallssh)
- Turn blur, shadows and animations off where the CPU draws the screen, and draw the pointer on virtual GPUs that need it, by [@itscallssh](https://github.com/itscallssh)
- Simurvan's own motion: windows glide in and fold away, workspaces drift, quick and calm, with its own curves instead of the compositor's stock set, by [@itscallssh](https://github.com/itscallssh)
- Arch's [multilib] on x86_64 (32-bit libraries for Steam and Wine), at the same dated snapshot as the rest, by [@itscallssh](https://github.com/itscallssh)
- The Simurgh as the bar's menu button, in the theme's accent colour, and a lower bar (34 px), by [@itscallssh](https://github.com/itscallssh)
- Display modes up to each screen's native resolution, on the laptop and every external monitor, so a virtual GPU's oversized modes are never offered, by [@itscallssh](https://github.com/itscallssh)
- All supported apps follow the theme: the GTK 4 and GTK 3 apps, btop, bat, fzf, LazyGit, mpv, imv, LazyDocker, Zed, qutebrowser and the Qt apps' palette in the theme's colours, Code, Firefox, Signal, Obsidian and Telegram in its dark or light, dark or light switching live, Chromium's new profiles on the GTK theme, by [@itscallssh](https://github.com/itscallssh)
- Run the slow VM checks on a pull request only once it has the `full-ci` label, and on every merge to main, so a pull request's pushes get the fast checks in minutes, by [@itscallssh](https://github.com/itscallssh)
- The Yaru icon theme for the desktop's icons, in Nautilus and the Simurvan menu's apps, with Adwaita behind it: our own package from its pinned release, on the ISO, by [@itscallssh](https://github.com/itscallssh)
- Simurvan's Neovim: our own configuration, whole with no network from the first start (plugins, parsers and language servers from packages, nothing downloaded), coloured by the desktop's theme and recoloured the moment it changes, with debugging, tests, Git and a Persian-layout Normal mode, by [@itscallssh](https://github.com/itscallssh)
- Install in the Simurvan menu: languages, browsers and apps in seven sections, one tap to add or remove, with a snapshot before each, by [@itscallssh](https://github.com/itscallssh)
- The essential apps come on the ISO and install with the system, ready with no network: Chromium, the editor's language servers, LazyGit and the everyday apps, by [@itscallssh](https://github.com/itscallssh)
- Add seven themes, each with its own 4K wallpaper of the Simurgh in flight and colours drawn from it for the bar, the panels and the terminal; Sunset, the Simurgh at sunset, is the default, by [@itscallssh](https://github.com/itscallssh)
- Add a new bar where every part opens its own panel, each with its own key, by [@itscallssh](https://github.com/itscallssh)
- Make the bar calm: switches show only while they are on, numbers live in the panels, by [@itscallssh](https://github.com/itscallssh)
- Move the bar to any edge by dragging it, or with Shift+↑ / Shift+↓ in bar mode (`SUPER+X`), by [@itscallssh](https://github.com/itscallssh)
- Add the Simurvan menu: apps, panels, projects and the session in one search, in seven groups, by [@itscallssh](https://github.com/itscallssh)
- Add one list of every action, shared by the menu, the keys and the Keys panel, by [@itscallssh](https://github.com/itscallssh)
- Add an on-screen display for volume, microphone, brightness and keyboard layout, whatever changed them, by [@itscallssh](https://github.com/itscallssh)
- Serve notifications from the shell, with actions, inline replies, do not disturb and quiet hours (mako stays as the fallback), by [@itscallssh](https://github.com/itscallssh)
- Add a notification centre: how many are new first, quiet rows, keys for every action, by [@itscallssh](https://github.com/itscallssh)
- Make Notifications say what matters first, end do not disturb in an hour or in the morning, show each app's icon and a notification's picture, and mute an app with M, by [@itscallssh](https://github.com/itscallssh)
- Add a Wi-Fi panel that holds the whole network: ping, live speed, IP, gateway, DNS presets, a speed test and a QR code to share, by [@itscallssh](https://github.com/itscallssh)
- Add a sound mixer: speakers, microphone and every app playing, each with its own level, by [@itscallssh](https://github.com/itscallssh)
- Add a Bluetooth panel: connected, paired and nearby devices, with their battery, by [@itscallssh](https://github.com/itscallssh)
- Add a battery panel: time left, power mode and stop charging at 80 percent, by [@itscallssh](https://github.com/itscallssh)
- Add a display panel: resolution, refresh rate, scale, rotation, brightness and night light, and a new mode is tried before it is kept, by [@itscallssh](https://github.com/itscallssh)
- Add a keyboard and touchpad panel: layouts, repeat, speed, natural scroll and tap to click, by [@itscallssh](https://github.com/itscallssh)
- Add a calendar: today first, a large square month, and an optional Solar Hijri date, by [@itscallssh](https://github.com/itscallssh)
- Make every panel answer the same way: status always shown, results said on the row, delete asks twice, keyboard reach everywhere, by [@itscallssh](https://github.com/itscallssh)
- Give panels the same frame as open apps and make them quieter: title only in the header, key hints only once the keyboard is in use, by [@itscallssh](https://github.com/itscallssh)
- Make the Media panel quiet and whole: playing or paused first, a large square cover, Shift+←/→ to seek, by [@itscallssh](https://github.com/itscallssh)
- Make Media name the track and its app: the title first, the app's icon on the cover, chips for each player, its own volume, shuffle and repeat, the time left and drag to seek, by [@itscallssh](https://github.com/itscallssh)
- Make the Keyboard panel only the answer: the layout typing now, the key that switches and your layouts as chips; every keyboard, touchpad and mouse setting moves to Setup › Keyboard in the menu, where Typing lists the languages with their layouts, by [@itscallssh](https://github.com/itscallssh)
- Make the Keys panel quick to learn: the keys used most in large caps, groups as chips 1 to 4, find a key by a word or by pressing it, Enter runs it, by [@itscallssh](https://github.com/itscallssh)
- Make New project the fastest way to turn a folder into a project: the folder said first with its branch and last change, your git folders newest first picked by 1 to 9, a name clash said at once, Enter adds and opens it, by [@itscallssh](https://github.com/itscallssh)
- Test every panel at work on the installed system in the end-to-end VM: each opens by its key, its own keys and commands drive virtual Wi-Fi, sound, battery, media, notifications, screen and keyboard, one result line per panel, by [@itscallssh](https://github.com/itscallssh)
- Add an Updates panel: update with one key, see what changes, roll back to an earlier system, by [@itscallssh](https://github.com/itscallssh)
- Make Wi-Fi say how good the connection is in words, with one live graph, four tool tiles and Saved networks first, by [@itscallssh](https://github.com/itscallssh)
- Show connected Bluetooth devices as cards with their battery, and say first which battery is running out or where the sound plays, by [@itscallssh](https://github.com/itscallssh)
- Make Sound say first where it plays, show the sound live, and say which app listens to the microphone, by [@itscallssh](https://github.com/itscallssh)
- Make Display name the screen first and show every resolution, rate, text size and rotation as a choice you can see, by [@itscallssh](https://github.com/itscallssh)
- Make Battery say how long it lasts and until when, with a graph of the last six hours, by [@itscallssh](https://github.com/itscallssh)
- Make Calendar a large square with day tiles, and check its Solar Hijri days, by [@itscallssh](https://github.com/itscallssh)
- Rebuild the Simurvan menu: your most used apps, an app grid, sections, lit matches and sums, by [@itscallssh](https://github.com/itscallssh)
- Add Update and System to the menu, with About and Date and time panels; the bar shows updates only when they wait, by [@itscallssh](https://github.com/itscallssh)
- Start the terminal in the folder you are looking at, search history by what you typed, and give it a quiet prompt and look, by [@itscallssh](https://github.com/itscallssh)
- Let the terminal understand you: a folder's name goes there, a missing program names its package, long commands say when they are done, by [@itscallssh](https://github.com/itscallssh)
- Show every device's firmware version and update it from its maker once you say yes, with no network until then and the reason in plain words when it cannot be done, by [@itscallssh](https://github.com/itscallssh)
- Make every installed machine the same as a fresh install: `simurvan update` brings the base packages, units and settings added since, keeps what you removed or edited on purpose and says so, by [@itscallssh](https://github.com/itscallssh)
- Take away from every machine what leaves the base set: only what Simurvan installed, only when nothing needs it, in one transaction for a replacement, and nothing asked of pacman when nothing changed, by [@itscallssh](https://github.com/itscallssh)
- Install on aarch64 only what its pinned copy has: bash-completion, fzf, pkgfile and fwupd come to aarch64 with the next snapshot move, x86_64 keeps them, by [@itscallssh](https://github.com/itscallssh)
- Type a setting in the menu and Enter does it: "brightness 40", "wifi off", "mute", "power saver", the same every time and offline, by [@itscallssh](https://github.com/itscallssh)
- Keep the menu quick: opening it starts no program, checked over 50 opens on every change, by [@itscallssh](https://github.com/itscallssh)
- Time every panel, not only Wi-Fi: each opens within the same 100 ms as the menu on every change, by [@itscallssh](https://github.com/itscallssh)

## Screenshots

| | |
|---|---|
| ![Desktop](docs/screenshots/desktop-1.png) | ![Desktop](docs/screenshots/desktop-2.png) |
| ![Desktop](docs/screenshots/desktop-3.png) | ![Quick settings and doctor](docs/screenshots/desktop-4.png) |

## Why

Most opinionated Linux setups are a beautiful collection of dotfiles. Simurvan
is a system with a core:

- **Project workspaces.** One key brings back a project exactly as you left it:
  terminals, editor, browser profile, window layout. Even after a reboot.
- **One command palette for everything.** Apps, files, windows, clipboard,
  settings, and actions inside apps, all a few keystrokes away.
- **One file describes your machine.** `system.toml` rebuilds your whole setup
  on a new laptop with one command.
- **Updates you can't be afraid of.** Every update is preceded by a btrfs
  snapshot, checked after it lands, and rolled back automatically if it fails.
  Packages come from a tested Simurvan repository, not straight from upstream.

## What works today

| Component | State |
|---|---|
| `simurvan config check / init / path` | ✅ working, tested |
| `simurvan doctor` (read-only health checks) | ✅ working, tested |
| Installer preflight checks and resumable step runner | ✅ working, tested |
| Installer base steps (packages, snapper) | 🧪 alpha, VM only; `--dry-run` proven on a real install in CI |
| `simurvan update` / `rollback` (snapshot, health check, automatic undo, power-cut recovery) | 🧪 alpha, proven in VM tests, see [ROLLBACK.md](docs/ROLLBACK.md) |
| `simurvan` as a signed pacman package (`testing` channel); installed systems update from the signed repository | 🧪 alpha, see [packaging](packaging/README.md) |
| `simurvan apply` | ⏳ phase 2 |
| Shell, palette, project workspaces | ⏳ phases 3–4 |
| Desktop config in sections (`monitors`, `apps`, `keys`, `bar`, ...), each read from three layers: `/usr/share/simurvan`, `/etc/simurvan`, `~/.config/simurvan`; screens scaled from their real size ([CONFIG.md](docs/CONFIG.md), ADR 0028) | 🧪 alpha, VM only |
| Porcelain / Lapis themes with contrast tests, `simurvan theme` | ✅ tokens and app configs, see [DESIGN.md](docs/DESIGN.md) |
| Installer ISO (guided whole-disk install) | 🧪 alpha, VM only, see [ISO.md](docs/ISO.md) |
| Hardware table: drivers, firmware and tools chosen by device id, held to the snapshot's kernel (`simurvan hardware plan`, ADR 0042, 0044) | 🧪 alpha: matched on recorded ids, not verified on real hardware, see [HARDWARE.md](docs/HARDWARE.md) |

## Roadmap

We work through [ROADMAP.md](docs/ROADMAP.md) in order. A phase is finished
only when every item on its checklist is ticked and its exit criterion is met;
work on the next phase does not start before that.

| Phase | Exit criterion | Release |
|---|---|---|
| 0 Foundation | CI green; specs reviewed; `simurvan` org | 0.0.1 |
| 1 Stable base | 30 days daily use, zero breakage; VM install < 15 min in CI | 0.1 alpha |
| 2 Core + config | whole machine rebuilt from one file in a VM | 0.2 |
| 3 Shell + palette | palette < 50 ms; shell idle < 150 MB | 0.3 |
| 4 Projects | exact restore after reboot | 0.5 public beta |
| 5 Experience | no common task needs a text editor | 0.8 |
| 6 Launch | two releases with no critical bugs | 1.0 |

Three repositories ([ADR 0011](docs/adr/0011-three-repositories.md)): this one
(source, and the ISO as a release asset), `simurlabs/pkgs` (the signed pacman
repository), and your own repository holding your `system.toml`.

## Try it (developers)

```sh
git clone --single-branch https://github.com/simurlabs/os && cd os
cargo build --release
./target/release/simurvan doctor
./target/release/simurvan config init
./target/release/simurvan config check

# On a fresh Arch VM (UEFI, btrfs root):
./installer/install.sh --dry-run
```

## Getting the ISO

The ISO is built by GitHub Actions ([iso.yml](.github/workflows/iso.yml)):
open **Actions → ISO → Run workflow** and download the `simurvan-iso` artifact
(unsigned, for testing), or push a `v*` tag: the ISO is then signed by the
release key and attached to the release with its `.sha256` and `.sig`.
Check both before you write it to a stick: [docs/INSTALL.md](docs/INSTALL.md).
Moving the repository to the `simurvan` organization is covered in
[docs/ORGANIZATION.md](docs/ORGANIZATION.md).

## Requirements

Arch Linux · UEFI boot · btrfs root filesystem · Intel, AMD or NVIDIA
graphics: what each machine gets, and what is verified, is in
[HARDWARE.md](docs/HARDWARE.md) (ADR 0042 superseded
[ADR 0005](docs/adr/0005-hardware-scope.md)'s Intel/AMD-only scope).

## Contributing

Stability comes first, so every change needs tests and a rollback story.
Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a PR.

## License

[GPL-3.0-only](LICENSE) © Saman Shirdel and contributors.

Logo artwork: see [docs/assets/simurgh/LICENSE](docs/assets/simurgh/LICENSE), not covered by GPL-3.0-only. "Simurvan" and the Simurgh logo are trademarks of Saman Shirdel.
