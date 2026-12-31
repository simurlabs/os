<div align="center">

# Simurvan

**The system that remembers your work.**

A keyboard-first Linux desktop for developers, built on Arch Linux and Hyprland,
designed around one rule: *it never breaks.*

[Vision](docs/VISION.md) · [Install](docs/INSTALL.md) · [Keybindings](docs/KEYBINDINGS.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md)

</div>

> **Status: alpha.** The latest release is `0.1.0-alpha.2` (2026-12-24);
> alpha 3 is in progress. Try it in a virtual machine or on a spare disk,
> not yet on the machine you work on.

## What it is

Simurvan is a whole system, not a set of dotfiles: its own installer, its own
desktop shell, its own package repository and a core in Rust that every part
of it goes through.

- **Updates you never have to fear.** Every update runs between two btrfs
  snapshots, is checked once it lands, and is undone by itself if anything
  fails, even after a power cut. Packages come from Simurvan's own signed
  repository, held at a tested, dated snapshot of Arch. Your data, and what
  your apps keep (databases, containers, virtual machines), is never rolled
  back with the system.
- **One desktop, its own.** A bar, panels for Wi-Fi, sound, Bluetooth,
  battery, display, media and notifications, a menu that finds apps,
  settings and actions as you type, and a lock screen that is only the
  password field (and your finger, once you set one). The menu and every
  panel open within 100 ms, checked on every change.
- **Keyboard first.** Every action has a key, listed in one place (SUPER+/).
  The mouse works everywhere; it is never required.
- **One look, everywhere.** A theme is three colours; Simurvan derives the
  rest, checks every pair can be read, and dresses the terminal, the editor
  and your apps in it, switching live.
- **Your machine, read as it is.** Drivers and firmware chosen by your
  hardware's ids, `simurvan doctor` for an honest health check, and the
  About room showing what the machine really has.

## Get it

Download the ISO from the [latest release](https://github.com/simurlabs/os/releases)
and check its signature before you write it to a stick:
[docs/INSTALL.md](docs/INSTALL.md). The installer is guided: whole disk or
in free space next to another system, with the system optionally
encrypted.

**Needs:** an x86_64 machine with UEFI (Secure Boot off) and 2 GiB of RAM.
Intel, AMD and NVIDIA graphics are supported; what each machine gets, and
what has been verified on real hardware, is in [HARDWARE.md](docs/HARDWARE.md).

## Channels and updates

Stable is the release; Release candidate is the next release while it is
being finished; Edge is every change on main that passed its checks. Every
update is signed, never goes back a version, and Stable is byte for byte
what Release candidate served: [docs/CHANNELS.md](docs/CHANNELS.md).

## Build from source

```sh
git clone https://github.com/simurlabs/os && cd os
cargo build --release
./target/release/simurvan doctor
```

How the pieces fit: [ARCHITECTURE.md](docs/ARCHITECTURE.md). The command
line: [CLI.md](docs/CLI.md). The ISO and the installer: [ISO.md](docs/ISO.md).
Updates and rollback: [ROLLBACK.md](docs/ROLLBACK.md). Themes:
[THEMES.md](docs/THEMES.md).

## Roadmap

We work through [ROADMAP.md](docs/ROADMAP.md) in order: a phase is done only
when every item on its checklist is ticked and its exit criterion is met.
The road to 1.0 runs through a stable base (0.1), one file that rebuilds the
machine (0.2), project workspaces restored exactly after a reboot (0.5) and
two releases with no critical bug (1.0).

## Contributing

Stability comes first, so every change comes with its tests, a recorded
decision ([docs/adr](docs/adr/README.md)) and a way back. Read
[CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

## License

[GPL-3.0-only](LICENSE) © Saman Shirdel and contributors.

Logo artwork: see [docs/assets/simurgh/LICENSE](docs/assets/simurgh/LICENSE), not covered by GPL-3.0-only. "Simurvan" and the Simurgh logo are trademarks of Saman Shirdel.
