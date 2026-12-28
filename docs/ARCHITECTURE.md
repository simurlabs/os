# Architecture

## Layers

```
 5  Apps            settings app, theme & plugin store              (phase 5–6)
 4  simurvan-shell   Quickshell/QML: bar, notifications, OSD, palette (phase 3)
 3  simurvand        Rust core daemon, D-Bus API                      (phase 2)
 2  simurvan CLI     doctor, config, update, rollback, apply          (phase 0–2)
 1  Simurvan repo    signed pacman repo with pinned, tested versions  (phase 1)
 0  Arch Linux      btrfs root + snapper, UEFI                       (phase 1)
```

Each layer depends only on layers below it. A failure in a higher layer must
never prevent a lower layer from working: if the shell crashes, the CLI still
rolls back; if the daemon is down, the compositor still runs.

## Workspace layout

```
crates/
  simurvan-config   system.toml model, parser, validator (no I/O beyond reading)
  simurvan-doctor   read-only health checks against an injectable Host
  simurvan-theme    theme tokens + WCAG contrast checks for shipped themes
  simurvan-status   machine status and controls for the shell
  simurvan-system   update with automatic undo, rollback, btrfs layout, /boot copy
  simurvan-cli      the `simurvan` binary; thin glue over the libraries
installer/         bash installer: preflight, resumable steps, package lists
config/            shipped example config (tested to be valid)
docs/              vision, architecture, ADRs, specs
tests/             installer tests (Rust tests live next to each crate)
```

## Installed layout (ADR 0028)

```
/usr/share/simurvan/        everything Simurvan owns, sealed by MANIFEST.sha256
  bin/                      greeter, session, text-session, firstboot, setup-user, console-font, pacman-fetch, pacman-repo, apps-online, open-app
  config/                   greetd.toml, repo.conf, hardware.toml (the hardware table, ADR 0042)
  hypr/                     layers.lua + sections: monitors env input look apps autostart rules keys; lid.lua (ADR 0160)
  greeter/                  the login screen's Hyprland file
  shell/                    Quickshell: bar/ panels/<page>/ launcher/<page>/ greeter/ signin/ services/ components/ settings/
                            (one folder per panel or menu page, each with section.json; ADR 0352)
  themes/ boot/ fonts/ skel/
/etc/simurvan/              machine layer: installer, `simurvan machine detect`, the admin
~/.config/simurvan/         user layer: the user's own section files
```

Each desktop section is read system, then machine, then user; a later
layer wins, a missing file is skipped, a broken one is reported and the
rest still loads (`hypr/layers.lua`, `shell/services/Layers.qml`). Only
what another tool reads in its own place stays outside: systemd units,
libalpm hooks, real copies of the Plymouth theme and console fonts (for
the initramfs), fontconfig and snapper files. `/usr/lib/simurvan` holds
compatibility links for one transition.

## Key design decisions

Recorded as ADRs in [docs/adr](adr/):

- [0001](adr/0001-arch-linux-base.md) Arch Linux as the base
- [0002](adr/0002-rust-core.md) Rust for the core and CLI
- [0003](adr/0003-single-config-file.md) One validated TOML file describes the machine
- [0004](adr/0004-own-package-repo.md) Our own pacman repo with release channels
- [0005](adr/0005-hardware-scope.md) Intel/AMD only until 1.0-beta
- [0006](adr/0006-snapshot-before-change.md) Snapshot before every system change
- [0007](adr/0007-iso-installer-uses-archinstall.md) The ISO installer drives archinstall
- [0008](adr/0008-rollback-by-subvolume-swap.md) Undo updates in place; roll back by swapping the root subvolume
- [0009](adr/0009-update-journal.md) An update journal, recovered at boot
- [0010](adr/0010-fallback-boot-entry.md) Boot the kernel from before the update while an update runs
- [0011](adr/0011-three-repositories.md) Three repositories: source with the ISO, packages, the user's config
- [0012](adr/0012-dated-arch-snapshots.md) to [0020](adr/0020-second-repository-host.md): dated Arch snapshots, stable by promotion, graphical login, Quickshell, aarch64, package caches, a second repository host
- [0021](adr/0021-limine-bootloader.md) Limine is the boot loader (phase 1A; supersedes 0010 when done)
- [0022](adr/0022-native-installer.md) Simurvan's own installer on the ISO (phase 1B; supersedes 0007 when done)
- [0023](adr/0023-dual-boot-free-space-and-boot-look.md) to [0027](adr/0027-image-install-rescue-and-verified-boot.md): dual boot, encryption, a medium checked before the disk (an integrity check, ADR 0146), the ISO's boot look, the next-generation ISO
- [0028](adr/0028-one-home-for-simurvan-files.md) One home for Simurvan's files (`/usr/share/simurvan`), three config layers, a sectioned desktop config
- [0029](adr/0029-machine-state-converges.md) Machine state converges on every update (`simurvan state`)
- [0030](adr/0030-latin-first-keyboard.md) to [0034](adr/0034-boot-screen-holds-the-prompt.md): a Latin first keyboard layout, the firmware entry by partition, TRIM through encryption, the keyboard before unlock, the passphrase on the boot screen
- [0035](adr/0035-small-live-initramfs-and-own-gpu-fallback.md) A small, fast live initramfs; installed systems get a fallback image with their own GPU only

Visual language: [DESIGN.md](DESIGN.md).

## Safe update flow (phase 1)

```
sudo simurvan update                       (crates/simurvan-system)
  1. checks: root, update lock, no pacman lock, @/@snapshots layout
  2. copy /boot kernel files into @ (/var/lib/simurvan/boot)
  3. snapper pre snapshot
  4. pacman -Syu (snap-pac skipped: this pair covers the transaction)
  5. copy /boot again, snapper post snapshot
  6. health: pacman -Dk, kernel files for every installed kernel,
     pacman/snapper/Hyprland/qs/simurvan start
  7. pass  -> delete the snapshots of updates older than the newest keep_snapshots
     fail  -> snapper undochange pre..post, old kernel files back in /boot
```

`sudo simurvan rollback N` swaps the root subvolume for snapshot N, from the
next boot. See [ROLLBACK.md](ROLLBACK.md) and ADR 0008.

## Config apply flow (phase 2)

```
system.toml --parse--> SystemConfig --validate--> Diagnostics
                              |
                              v
                     plan (pure function): list of file writes and commands
                              |
           --dry-run: print plan        apply: snapshot, write atomically, reload
```

The planner is a pure function from config to actions, so it is fully unit
tested without touching a machine. Generated files carry a header saying they
are managed by Simurvan; hand edits are detected and reported, never silently
overwritten.

## Error handling rules

- Libraries return typed errors (`thiserror`); only the CLI turns them into
  messages and exit codes.
- No `unwrap` in non-test code (enforced by clippy `deny`).
- Validation reports every problem at once, never just the first.
- Every file write is atomic (temp file, fsync, rename, fsync dir).

## Performance budgets (enforced from phase 3)

| Metric | Budget |
|---|---|
| Palette open-to-visible | < 50 ms |
| Shell idle RSS | < 150 MB |
| `simurvan doctor` | < 200 ms |
| Login to usable desktop | < 3 s on a 2018 laptop with SSD |
