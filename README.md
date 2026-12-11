<div align="center">

# Simurvan

**The system that remembers your work.**

A keyboard-first Linux desktop for developers, built on Arch Linux and Hyprland,
designed around one rule: *it never breaks.*

[Vision](docs/VISION.md) · [Architecture](docs/ARCHITECTURE.md) · [Roadmap](docs/ROADMAP.md) · [Keybindings](docs/KEYBINDINGS.md) · [فارسی](docs/fa/README.md)

</div>

> **Status: pre-alpha (phase 0 → 1).** Not ready for daily use. Test only in a
> virtual machine or on a spare disk.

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
| Chini / Lajvard themes with contrast tests, `simurvan theme` | ✅ tokens and app configs, see [DESIGN.md](docs/DESIGN.md) |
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
