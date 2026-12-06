# 0028. One home for Simurvan's files, three layers, sectioned config

- Status: accepted; decision 2 amended by [0060](0060-an-empty-machine-file-is-detections.md) (an empty machine file is detection's; doctor says empty)
- Date: 2026-12-02

## Context

Simurvan's own files are spread over the installed system today:

- `/usr/lib/simurvan`: greeter, session, firstboot, setup-user,
  console-font, pacman-fetch, pacman-repo.sh, repo.conf.
- `/usr/share/simurvan`: boot (limine.png), greetd.toml, hypr, skel,
  shell, themes, MANIFEST.sha256.
- Places other tools read: systemd units and drop-ins, libalpm hooks, the
  plymouth theme, kbd console fonts, `/etc/fonts/local.conf`, the snapper
  filter, the license and docs.

Only `/usr/share/simurvan` is sealed by `MANIFEST.sha256`, so `simurvan
doctor` does not notice a changed greeter or session script. A reader
cannot tell from the tree what belongs to what. The desktop config is one
long file (`hypr/simurvan.lua`), and nothing says which part of a setting
comes from the package, from this machine or from its user.

Saman asked on 2026-12-02: every core file under `/usr/share/simurvan`,
organized by purpose; after install the system is fully configured for his
30-day daily-use test with zero setup (screens detected and scaled, default
apps set); the config organized by section (bar, shell, keys, ...) so it
is easy to read; strict layers: system, machine, user. Built for
programmers and machine learning.

## Decision

1. **One home.** `/usr/share/simurvan` holds everything Simurvan owns,
   laid out by purpose:

   | Directory   | Holds |
   |-------------|-------|
   | `bin/`      | Simurvan's own programs: greeter, session, firstboot, setup-user, console-font, pacman-fetch, pacman-repo, apps-online, open-app. All are shell scripts, architecture independent, so `/usr/share` fits. Mode 755. |
   | `config/`   | System defaults read by those programs: `greetd.toml`, `repo.conf`. |
   | `hypr/`     | The desktop's Hyprland sections, their loader (`layers.lua`) and hypridle. The path stays: every user's `~/.config/hypr/hyprland.lua` requires `/usr/share/simurvan/hypr/simurvan`. |
   | `greeter/`  | The login screen's Hyprland file (`hyprland.lua`, was `hypr/greeter.lua`). |
   | `shell/`    | Quickshell: `bar/`, `panels/`, `greeter/`, `services/`, `components/`, `settings/` (the system layer of the shell's sections). Entry points stay `shell.qml` and `greeter.qml`. |
   | `themes/`   | Rendered theme files. |
   | `boot/`     | Limine wallpaper; `plymouth/`, the boot screen's source. |
   | `fonts/`    | Console fonts. |
   | `skel/`     | First copies of the user's own files, the user layer included. |
   | `MANIFEST.sha256` | Seals everything above, `bin/` included. |

2. **Three layers.** Every section of the desktop is read from three
   places, always in this order; a later layer wins:

   | Layer   | Path | Owner | Who writes it | When | Sealed |
   |---------|------|-------|---------------|------|--------|
   | system  | `/usr/share/simurvan` (`hypr/<section>.lua`, `shell/settings/<section>.json`) | the `simurvan` package | pacman | install and update of the package | yes, `MANIFEST.sha256`, checked by `simurvan doctor` |
   | machine | `/etc/simurvan` (`<section>.lua`, `<section>.json`, `keyboard.lua`, `machine.txt`) | root | the installer (`keyboard.lua`); `simurvan machine detect` (`monitors.lua`, `env.lua`, `machine.txt`); the admin (any other file, or a generated one whose first line was removed) | install; every boot (`simurvan-machine.service`); package install and update | no |
   | user    | `~/.config/simurvan` (`<section>.lua`, `bar.json`, `panels.json`) | the user | setup-user writes short commented stubs once; then only the user | first login (installer); never again | no |

   Sections, in load order: `monitors`, `env`, `input`, `look`, `apps`,
   `autostart`, `rules`, `keys`; the shell's: `bar`, `panels`. Rules:
   - A missing file is skipped without a word. A broken one is reported
     (Hyprland's config error, the shell's log) and the next layer and
     section still load. Nothing in `/etc` or a home can take the desktop
     down.
   - One loader implements this once: `hypr/layers.lua` for Hyprland (the
     desktop loads all three layers; the login screen loads the machine
     layer of `monitors`, `env` and `input`, having no user), and
     `shell/services/Layers.qml` for the shell (key by key, keys starting
     with `//` are comments). No section file repeats it.
   - The installer's keyboard (`/etc/simurvan/keyboard.lua`) is the first
     file of the machine layer of `input`.
   - A file `simurvan machine detect` wrote starts with its marker line;
     detection replaces only such files, so the admin's own are kept.
   - `simurvan doctor` reports each layer (`layers`): system sealed or not;
     each machine file and who wrote it (detected, installer, admin); how
     many sections the user has. It warns when the machine layer was never
     written on a system whose package writes it at every boot.

3. **Thin outside.** These stay where their tool reads them, hold no logic
   of their own and name a path under `/usr/share/simurvan`:
   - systemd units and drop-ins (`/usr/lib/systemd/{system,user}`):
     `ExecStart=` points into `bin/` or `/usr/bin/simurvan`.
   - libalpm hooks (`/usr/share/libalpm/hooks`): `Exec=` runs
     `/usr/bin/simurvan`.
   - Plymouth theme (`/usr/share/plymouth/themes/simurvan`) and console
     fonts (`/usr/share/kbd/consolefonts`): real copies, not links, because
     mkinitcpio copies them into the initramfs, where a link can dangle
     (no splash, no font at the passphrase prompt). `simurvan doctor`
     checks each copy against its source in `boot/plymouth/` and `fonts/`.
   - `/etc/fonts/local.conf`, `/etc/snapper/filters/simurvan.txt`: where
     fontconfig and snapper read; the admin may edit them.
   - `/usr/bin/simurvan`, `/usr/share/licenses/simurvan`,
     `/usr/share/doc/simurvan`: Arch packaging standard.

4. **Existing installs keep working.** For one transition the package
   ships `/usr/lib/simurvan/*` as links into `bin/` and `config/`
   (`pacman-repo.sh` to `bin/pacman-repo`, `repo.conf` to
   `config/repo.conf`), so a running greeter, a caller with an old path or
   an old note keeps working during and after the update.
   `bin/pacman-repo` finds `repo.conf` beside it (checkout, ISO, old link)
   or in `../config`. `simurvan doctor` warns when a file in
   `/etc/systemd/system`, `/etc/greetd` or `/etc/pacman.d/hooks` still
   names `/usr/lib/simurvan/`. The links go in a later ADR, not before
   Phase 2.

5. **The user's files stay theirs.** Nothing in a home is rewritten.
   `~/.config/hypr/hyprland.lua` and `user.lua` keep working; `user.lua` is
   still loaded last. A fresh install works with every user file empty.

6. **Apps.** One table, `simurvan.apps` (the `apps` section): terminal
   foot, launcher fuzzel, files Nautilus, browser Chromium, editor Neovim
   in foot. The keys use it, so `simurvan.apps.browser = "firefox"` in
   `~/.config/simurvan/apps.lua` changes `MOD+B`. setup-user places
   `~/.config/mimeapps.list` when there is none (folders to Nautilus;
   http, https and HTML to Chromium; plain text to Neovim) and
   `~/.config/chromium-flags.conf` (`--ozone-platform-hint=auto`). New
   keys, checked against KEYBINDINGS.md: `MOD+E` files, `MOD+B` browser,
   `MOD+N` editor. `MOD+E` was planned as the editor and `MOD+N` as the
   notification center (neither was bound); the editor moves to `N`, and
   the notification center's chord is chosen when it exists. `MOD+ALT`
   stays the user's. `MOD+B` runs the browser through `bin/open-app`,
   which shows a notification instead of failing silently when the
   browser is not installed yet (decision 9).

7. **Screens.** Every screen at its preferred mode, placed automatically,
   scaled from its real size. `simurvan machine detect` reads each
   connected output in `/sys/class/drm` (first mode, EDID size: the base
   block's centimetres as the kernel reports them, else the first detailed
   timing) and writes one `hl.monitor` per screen into
   `/etc/simurvan/monitors.lua`. The scale is the step nearest to
   *DPI / target*: target 135 for a laptop's own panel (eDP, LVDS, DSI;
   seen from closer), 110 otherwise; steps of 1/120 that keep the picture
   whole pixels (1, 1.25, 4/3, 1.5, 1.6, 5/3, 1.75, 2, 2.25, 2.4, 2.5, 8/3,
   3); never below 1. A screen with no size, smaller than 9 inches (a TV
   that reports its aspect ratio) or a size whose shape is not the
   picture's keeps Hyprland's own `scale = "auto"`. A screen plugged in
   later: the `monitors` section runs `simurvan monitors apply` on
   `hyprland.start`, `monitor.added` and `config.reloaded`; it reads
   `hyprctl -j monitors` and sets only screens whose scale differs, with
   `hyprctl eval 'hl.monitor(...)'` (the Lua config refuses `hyprctl
   keyword`). `simurvan.monitors.auto = false` in the user layer stops it.
   The function is unit-tested in Rust (`crates/simurvan-cli/src/machine.rs`).

8. **GPU fallbacks.** On VMware's GPU (`vmwgfx`) Quickshell's window shows
   black under Hyprland (Hyprland #16175, closed; aquamarine #360, open).
   `simurvan machine detect` then writes into `/etc/simurvan/env.lua`:
   `QT_QUICK_BACKEND=software`, `GSK_RENDERER=cairo`,
   `cursor.no_hardware_cursors`. `bin/greeter` and `bin/session` export
   the two variables themselves when `/sys/class/drm/card*/device/driver`
   is `vmwgfx`, for a machine where detection has not run yet. This is a
   workaround; it is not proven to fix the black login screen. Found while
   doing this: the login screen's Hyprland ended the greeter with
   `hyprctl dispatch exit`, which Hyprland 0.55+ evaluates as Lua
   (`hl.dispatch(exit)`), an error; Hyprland stayed up after the greeter
   ended and the text login never came. It now uses
   `hyprctl dispatch "hl.dsp.exit()"`.
   *Superseded in part by ADR 0036 (2026-12-03):* the software-rendering
   variables moved out of `env.lua` (Hyprland's own environment) into
   `/etc/simurvan/client.env`, for Hyprland's clients only, with
   `LIBGL_ALWAYS_SOFTWARE` added; `env.lua` keeps the cursor.

9. **Programmer and machine-learning defaults.** Every install gets:
   nautilus, neovim, xdg-utils, git, base-devel, python,
   python-pip, uv, ripgrep, fd, fzf, jq, btop, podman, podman-docker. All
   are in Arch's repositories on the pinned snapshot (2026/11/29, checked
   by name in `core.db` and `extra.db` of the Arch Linux Archive).
   - **Chromium comes online, not on the ISO** (decided 2026-12-02). It
     alone is 144 MiB of the ISO, and with it the ISO went over the 2 GiB
     limit. `simurvan-apps-online.service` (`bin/apps-online`) runs after
     `network-online.target` while Chromium is missing and installs it
     with `simurvan update --yes --add chromium` (amended 2026-12-02, after
     ISO E2E caught a bare `pacman -S` holding pacman's lock while the
     test's kernel update ran, and failing with no synced database): the
     update's lock, so it never runs beside another update or pacman; its
     snapshot pair, health check and undo; the machine's own Arch snapshot
     with pacman's normal `SigLevel` (never softened), and nothing else
     upgraded. While an installed package has an upgrade in those
     databases, `--add` refuses (installing beside it would be a partial
     upgrade) until `simurvan update` has run. The service is
     `Type=simple`, so the login screen never waits for the download.
     Not installed yet (no network, the archive down, a refusal) is not a
     failed unit: it is written to the journal, doctor's `apps` keeps it
     pending, and the next boot tries again; after a success the service
     disables itself. The browser key, the
     `apps` table and `mimeapps.list` keep Chromium; until it is
     installed, `MOD+B` says so in a notification, and doctor's `apps`
     line names it as pending (a note, not a warning).
   - **Podman, not Docker.** Podman runs containers without a daemon and
     without root; Docker needs `dockerd` running as root at every boot
     and a `docker` group that is root in all but name. `podman-docker`
     gives the `docker` command, so scripts and habits carry over.
   - **GPU compute is not installed by default.** CUDA needs NVIDIA's own
     driver, which Simurvan does not ship yet (ADR 0005); ROCm is large
     and useful only on supported AMD GPUs. The installer's hardware report
     names it (`gpu compute`: CUDA possible on an NVIDIA GPU, ROCm on an
     AMD one with `amdgpu`, with what to install), and so does
     `/etc/simurvan/machine.txt`.
   - They are in `simurvan-install-core`'s `DEVELOPER` list, not
     `installer/packages/base.txt`, until the aarch64 lock carries them
     (the next snapshot move); `base.txt` is a root of that lock, and the
     aarch64 base check refuses roots the lock lacks. A system installed
     earlier gets them with `sudo pacman -S` (doctor's `apps` check names
     the missing ones).

## Consequences

- `packaging/stage.sh` is the one definition of the layout: `bin/` at
  755, the copies, the old links (refuses a dangling one), the manifest.
  The repository mirrors it (`system/usr/share/simurvan/...`).
- Every path changed in one change: Lua, QML, Rust (`update.rs`'s
  pacman-fetch, doctor's hints and checks, the installer's setup-user and
  machine step), systemd units, greetd, `iso/build.sh`, `profiledef.sh`,
  tests, docs.
- Doctor now notices a changed greeter or session script, a changed
  Plymouth or font copy, and reports the layers and the default apps.
- Tests: `tests/hypr_lua_check.py` runs the loader with a machine layer
  written by `simurvan machine detect` and the user stubs, and checks the
  exact order (system, machine, user, per section), that a later layer
  wins (the user's browser reaches `MOD+B`), that missing files are silent
  and broken ones printed; `tests/package_test.sh` installs main's package
  first and upgrades it in place, then checks the tree, the seal, the
  copies, the links and greetd's path; `tests/greeter_test.sh` covers
  vmwgfx and the exit dispatcher; the ISO E2E test checks the machine
  layer, the user layer, Hyprland's config errors, doctor's `layers`
  line, the links, the copies and the installed apps on the exact head.
- Not tested: an update of an installed VM from the old layout (the
  package test covers the file change, not a running desktop); a real
  VMware machine; screens with a real EDID in a VM other than QEMU's.
- The ISO grows by the new packages: they go into the system image
  (`iso/make-image.sh` builds it from `simurvan-installer --packages`).
  Measured on 2026-12-02: main's ISO is 1678 MiB (run 46811379694, image
  359 MiB root + 30 MiB boot). The packages the image does not carry yet
  and the live root does not share are about 407 MiB compressed (Arch's
  package sizes, `%CSIZE%` of the 2026/11/29 snapshot, full dependency
  closure; Chromium 144 MiB of it), so about 2085 MiB: over the 2 GiB
  (2048 MiB) that `iso/build.sh` refuses. Decided: Chromium leaves the
  image and installs on the first boot with internet (decision 9), so
  the ISO is about 1939 MiB, under the limit; the other developer
  packages stay offline.
- Rollback: the change is one package version plus the installer's
  package list; a snapshot rollback brings back the old layout whole, and
  `/etc/simurvan` files written by detection are ignored by the old one.
