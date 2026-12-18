# Roadmap

A phase is done only when its **exit criterion** is met and every item on its
checklist is ticked. Phases are worked in order: the next one starts only when
the current one is done. Dates are estimates for one part-time developer.

| Phase | Weeks | Scope | Exit criterion | Release |
|---|---|---|---|---|
| 0 Foundation | 1–2 | repo, docs, ADRs, keybinding spec, CI, config + doctor | CI green; specs reviewed | 0.0.1 |
| 1 Stable base | 3–8 | installer, snapper, Simurvan repo, `update`/`rollback`, Limine (1A), own installer (1B) | 30 days daily use, zero breakage; VM install < 15 min in CI | 0.1 alpha |
| 2 Core + config | 9–14 | `simurvand` (D-Bus), planner, `apply --dry-run`, `apply` | whole machine rebuilt from one file in a VM | 0.2 |
| 3 Shell + palette | 15–22 | QML bar, notifications, OSD, palette + plugin API | palette < 50 ms; shell idle < 150 MB | 0.3 |
| 4 Projects | 23–30 | project workspaces, session save/restore | exact restore after reboot | 0.5 public beta |
| 5 Experience | 31–38 | settings app, live themes, focus modes, shortcut hints | no common task needs a text editor | 0.8 |
| 6 Launch | 39+ | ISO, docs site, plugin SDK, launch | two releases with no critical bugs | 1.0 |

## Phase 2 checklist

- [ ] `simurvand` on D-Bus
- [ ] Planner: what `system.toml` changes on this machine
- [ ] `simurvan apply --dry-run` and `simurvan apply`, inside a snapshot pair
- [ ] Hyprland and app configs generated from `system.toml` (ADR 0003)
- [ ] The user's `system.toml` in a git repository of their own; install, clone, `apply` gives the same machine (ADR 0011)
- [ ] VM test in CI: the whole machine rebuilt from one file (exit criterion)

## Phase 1 checklist

- [x] `simurvan update`: pre/post snapshots, health check, automatic undo
- [x] `simurvan rollback N` / `--list`: root subvolume swap, kernel files restored
- [x] Layout: `@snapshots`, mounts by name; ISO installer and install.sh set it up; doctor checks it
- [x] pacman hook keeping a copy of `/boot` in every snapshot
- [x] Simurvan pacman repository, signed (ADR 0004, 0011)
- [x] Hyprland, Quickshell and Qt only move after tests: all of Arch pinned by date per channel (ADR 0012)
- [x] Graphical login: greetd + Simurvan's own Quickshell greeter, quiet boot, text-login fallback (ADR 0014)
- [x] Stable channel by promotion: lock file, same bytes, 7-day time gate (ADR 0013)
- [ ] First promotion reconciled to stable; ISO end-to-end test installs from stable; new installs on stable
- [x] Installed systems use the signed repository: keyring + `[simurvan]` first in pacman.conf (ISO installer, install.sh; checked in iso-e2e)
- [x] VM test: break updates on purpose, prove undo and rollback (tests/e2e, aarch64 QEMU)
- [x] Update journal + boot-time recovery of an interrupted update (ADR 0009); no unverified update after pacman
- [x] `/boot` copy and restore crash-safe and idempotent; restore removes kernels the snapshot never had
- [x] Strict health check: missing programs fail, modules index, boot entries, fstab/passwd, judged against the state before
- [x] VM test of a power cut mid-update (tests/e2e stage 3) passing in CI
- [x] Fallback boot entry while an update runs: a half-written `/boot` still boots (ADR 0010)
- [x] Unattended install (`simurvan-install --answers`)
- [x] Same test in CI on x86_64 from the ISO (iso-e2e.yml: unattended install in about 2 minutes, 4 boots, power cut)
- [ ] `stable` channel, promoted from `testing` after CI and a week of use (ADR 0004)
- [x] aarch64 packages in the repository (ADR 0016-0018: pinned base copy, `testing-aarch64`; preview, `stable-aarch64` with promotion later)
- [x] Second host for the simurvan channels: codeberg.org/simurlabs/pkgs (ADR 0020)
- [ ] 30 days of daily use with zero breakage (exit criterion), counted on a machine installed by the phase 1B installer and booting through Limine (1A)
- [ ] Tag `v0.1.0`: the ISO attached to its GitHub release (ADR 0011)

Phase 1 is done when the list above and phases 1A, 1B and 1E (A to E;
F only if its probe passes) below are all
ticked.

### Phase 1A: Limine boot loader (ADR 0021)

UEFI x86_64. Done when every item is ticked with its test green in CI. Since
2026-11-30 the ISO installs Limine; machines installed before keep
systemd-boot and ADR 0010 until moved with `sudo simurvan boot migrate`. Every
item below is ticked (2026-12-01).

- [x] Architecture and ADR (0021; supersedes 0010 once this list is done)
- [x] Verify on OVMF that the pinned Limine consumes `LoaderEntryOneShot` once and honours `LoaderEntryDefault` with no `default_entry` (the trial boot rests on it): tests/limine/probe.sh, 10/10 (run 46325821628)
- [x] Limine pinned through the snapshot (`LIMINE=` in `packaging/snapshot.conf`, set by `move-snapshot.sh`); the probe, the ISO build and doctor refuse another version (ADR 0021 amendment; `move_snapshot_test.sh`, doctor unit tests, ISO E2E boot 1)
- [x] `simurvan-system::limine`: config writer and validator, ESP checks (mounted, FAT clean, free space), efivarfs Loader* variables, EFI binary install/update, unit tests with failure injection (`limine.rs`: 27 tests, with fail points at its ESP and EFI-variable writes; ISO E2E P)
- [x] ESP layout: `/EFI/simurvan/BOOTX64.EFI` + firmware entry, `/EFI/BOOT/BOOTX64.EFI`, `/limine/limine.conf`, slots `/simurvan/slot-a`, `slot-b` (ISO E2E boot 1)
- [x] Kernel and initramfs: previous kernel kept in a slot before every update; nothing the default entry boots is overwritten in place (ISO E2E J, K)
- [x] Update and recovery on Limine: slot armed before pacman, trial boot of a new kernel (one-shot + `panic=10 rd.shell=0 rd.emergency=reboot`), `simurvan-boot-check` blesses it, a failed trial is recorded and reported (ISO E2E J, K, M, N; unit tests; doctor)
- [x] Limine binary updated in two steps (primary, then the removable copy after a blessed boot): unit tests incl. a failed primary write. Not yet run end to end: the snapshot carries one Limine version, so the first snapshot move that brings a new one runs it for real
- [x] `layout.rs` (subvolid in the cmdline) and the `update.rs` health check (files every entry names) read Limine's config, next to `loader/entries` for machines still on systemd-boot; `boot.rs` copies the whole ESP, config and slots included (unit tests in `layout.rs` and `update.rs`)
- [x] Doctor: binary hashes, firmware entry, config parses and names existing files, slots complete, default names a real entry, ESP mounted, FAT, writable and with room for the next update, failed trial; installed, configured, registered and running Limine told apart, "unknown" when the firmware does not say (ADR 0021 amendment; doctor unit tests; ISO E2E boot 1 on OVMF)
- [x] Migration of an installed systemd-boot system to Limine, and the documented way back: `sudo simurvan boot migrate [--back]` (ADR 0021 amendment of 2026-12-01; `migrate.rs` unit tests with failure points; ISO E2E job `migrate`, run 46592389737 on `67f4660`: a systemd-boot install, a move whose trial panics and is undone by itself, a kept move, `--back`, six boots on OVMF)
- [x] ISO boots through Limine (UEFI; `iso/build.sh` swaps in the pinned Limine between mkarchiso's passes, ADR 0021 amendment of 2026-12-01): `tests/iso_limine_test.sh`; ISO E2E run 46586640876 on `a8e8f77`, the live ISO started by Limine 12.11.1 from its own El Torito image, entry Simurvan, quiet with the boot screen
- [x] UEFI end-to-end tests through the real chain (OVMF → Limine → kernel, never `-kernel`): fresh install boots; kernel update; previous-kernel fallback; update cut off by a power cut; missing and corrupted kernel or initramfs; invalid config refused before it is written; ESP full or not mounted refuses the update; failed trial (broken initramfs) comes back on the previous kernel by itself. In ISO E2E (x86_64, OVMF → Limine): fresh install; previous-kernel slot after a power cut (J, K); missing initramfs undone (D); an unbootable initramfs whose trial panics comes back on the previous slot by itself (Q, R); a full, read-only or unmounted ESP and an unparsable config refuse the update with nothing changed (P); the writer's refusal of an invalid config is unit-tested. a corrupted kernel image is caught by the update's health check (no boot signature) and undone before any reboot (S), since Limine stops at "Invalid kernel signature" and waits for a key (Limine probe). The real `linux` package updated from one Arch release to the next, its trial, and the previous kernel's slot running with its kept modules (U to X). All of it in ISO E2E run 46586640876 on `a8e8f77` (2026-12-01), the ISO itself started by Limine too; a config that would not check out is refused before it is written (`write_config`, unit tests)

### Phase 1B: Simurvan's own installer (ADR 0022)

The ISO, written to a USB stick, boots and starts the installer; the
installed disk boots Simurvan through Limine. Whole disk here; free space
next to another system is phase 1C (ADR 0023). Depends on phase 1A's
`simurvan-system::limine`.

Evidence below names the CI run whose log shows the check (ISO E2E run
46407618324 on `05d7ae2`, 2026-11-30: guided install and five boots; the
dual-boot job of the same run). Proven in VMs only; a first install on real
hardware by Saman is still to do.
Since 2026-11-30 the ISO runs this installer (archinstall is gone); the
open items below are what is still missing.

- [x] Architecture and ADR (0022; supersedes 0007 once this list is done)
- [x] `simurvan-install-core`: typed plan, steps through `Exec`, unit tests against fakes; an interrupted install starts again from the beginning on the same disk (ADR 0022 decision 5; ISO E2E: install cut off during the base system, then a full install)
- [x] Hardware preflight: UEFI, x86_64, memory, clock (`preflight.rs`, unit tests); network by the ISO's netcheck
- [x] Disk discovery: whole disks only; the boot USB, mounted, swap and device-mapper devices never offered; path, model, serial, size, partitions shown
- [x] Partitioning: GPT, ESP 1 GiB FAT32, btrfs with `@`, `@home`, `@snapshots`, `@log`, `@pkg`, mounted by name; erasing only after the disk path is typed back
- [x] Base system: pacstrap from the snapshot, packages downloaded ahead (ADR 0019), mkinitcpio
- [x] Limine installed by `simurvan-system::limine` (ADR 0021)
- [x] System and user: hostname, locale, time zone, keyboard, user with sudo, greetd, simurvan repository, keyring and package, snapper, first snapshot
- [x] Post-install verification before the reboot is offered
- [x] Terminal interface of Simurvan's own (Libron, Porcelain, own wording and flow), started on tty1 of the ISO; `--answers` for unattended installs (ISO E2E: installed through the interface; dual-boot job: `--answers`)
- [x] Interrupted and failed installs: I/O error, full disk, lost mount, power cut mid-install; a re-run on the same disk succeeds. ISO E2E: a cut during the base system, then a re-run on the same disk. Unit tests (fakes): a failing command stops at its step and names it (full disk shown as pacstrap's ENOSPC; an I/O error takes the same path), and a lost mount of the new root or its EFI partition stops before the next step writes into the live system. Real device faults are not injected
- [x] ISO integration: the installer replaces `simurvan-install` and archinstall (PR #44; ISO E2E run 46327749170: install, 5 boots, PASS)
- [x] End-to-end in CI on disposable virtual disks: ISO booted through its EFI loader in OVMF, installer starts, disk found, plan shown, nothing written without the typed confirmation, install, verification, reboot from the virtual disk through Limine into Simurvan; interrupted install then re-run. All of it is in ISO E2E; the live ISO boots through its own EFI loader (OVMF → the ISO's Limine since run 46586640876, systemd-boot before; the runner only adds the test's parameters to the menu entry)

### Phase 1C: dual boot, free space, the boot look (ADR 0023)

- [x] Architecture and ADR (0023; amends 0021 and 0022)
- [x] Free-space discovery (GPT gaps of 20 GiB or more) and the free-space plan: two partitions inside the gap, nothing else written (dual-boot E2E: partitions 5 and 6; 1 to 4 byte-identical)
- [x] Other systems found on every ESP and listed in Limine's menu after Simurvan's entries (Microsoft's boot manager, other EFI loaders); 5 s menu when present (dual-boot E2E: the boot manager by partition GUID, chainloaded)
- [x] Simurvan's look in Limine (branding, colours, wallpaper), checked by the validator (ISO E2E checks it on the installed system)
- [x] Plymouth theme `simurvan` from the initramfs to the login screen (ISO E2E: theme in the initramfs, `splash`). Its pixels on a real `plymouthd` and screen are not checked
- [x] *You*: the person's name, the user name suggested from it; *Where*: whole disk or free space; *Done*: the name's animation (unit tests in `tui.rs`; ISO E2E: the user carries the person's name)
- [x] Errors: one screen per failure saying what changed and what to do (unit test `a_stopped_install_says_what_changed`)
- [x] End-to-end in CI: install into the free space next to a dual-boot layout, other partitions byte-identical, the boot manager in the menu and booted once (dual-boot job; the stand-in is the EFI shell as `bootmgfw.efi`, not a real other system)
- [x] ADR 0024: disk encryption, every choice from a list (amends 0022, 0023)
- [x] Region and time zone: one list from tzdata with search (country, code, city, zone); keyboard: a searchable list (unit tests in `regions.rs` and `tui.rs`)
- [x] Disk encryption: LUKS2 root opened as `/dev/mapper/simurvan`, `sd-encrypt`, passphrase through a RAM key file; ISO E2E types the passphrase and runs an update, undo and rollback inside it. Proven: the passphrase opens the root on two boots, every entry opens it, doctor passes, a rollback works inside LUKS (dual-boot job). Also an update the health check undoes (initramfs deleted, /boot restored) and one it keeps, on the encrypted root (dual-boot job)

### Phase 1D: a medium that proves itself, a hardware report (ADR 0025)

- [x] ADR 0025 accepted (2026-11-30)
- [x] Signed manifest of the medium at build time; `simurvan-medium-check` on the live ISO; *Install* locked until the verdict is good (`simurvan-install-core::medium`; the build reads its own ISO back and checks it; ISO E2E: the live system's verdict is good and goes with the installed system; unit tests: a changed byte, a missing file, a wrong or missing signature, the copy in RAM, no medium found. Also: after `copytoram` the USB stick is still known as the boot disk and never offered for the install)
- [x] The medium check names the key (ADR 0146, audit SH-6): the release key's fingerprint compiled into the installer; *release* or *another key* (amber, on the first screen and *Summary*) in the verdict, worded as an integrity check; authenticity is the ISO's `.sig` checked before writing (verified boot is SH-21)
- [x] The ISO's Limine pins what it loads (ADR 0147, audit SH-21's boot part): each kernel, initramfs and the wallpaper by its BLAKE2b in `limine.conf`, the config's BLAKE2b enrolled in the binaries (`limine enroll-config`); a changed config, kernel or initramfs stops in Limine (`tests/limine/hash-probe.sh` on OVMF); tamper-evidence, not authenticity, until Secure Boot
- [ ] The release key's fingerprint published away from GitHub (audit SH-21; Saman)
- [x] Signed ISO releases: `.sha256` and `.sig` by the release key, checked by the publish step; `docs/INSTALL.md` says how to verify (`packaging/release-iso.sh`: a v* tag's ISO, its medium manifest included, must be signed by the key `repo.conf` names; release files are never replaced; `tests/release_iso_test.sh`)
- [x] The ISO starts as Simurvan (ADR 0026, asked by Saman before the hardware report): no menu, no Arch name anywhere while it starts, quiet, Simurvan's boot screen in Libron until the installer; live system named Simurvan (os-release, issue, host name)
- [x] Hardware report before the disk (GPU driver, Wi-Fi/Bluetooth firmware, Secure Boot, UEFI, disk health, RAM), saved to `/var/log/simurvan/hardware.txt`; unit tests from machine fixtures (`tests/fixtures/hardware/`; the two real-machine fixtures are written from real ids and kernel messages, to be replaced by recordings from those machines)
- [x] ISO E2E: corrupt-medium scenario (refused, target disk unchanged) and Secure Boot on (stop line, nothing written) (`tests/e2e/refuse-x86_64.sh`, job `refuse`: one byte of `airootfs.sfs` changed in the padding after the squashfs; OVMF secboot with test keys enrolled and the kernel signed by them, so Secure Boot is really enforced; the target disk byte-identical by SHA-256 in both; run 46579349289)
- [ ] One home for Simurvan's files, three layers, a sectioned desktop config (ADR 0028, asked by Saman 2026-12-02 for the 30-day test): everything under `/usr/share/simurvan` by purpose, links in `/usr/lib/simurvan` for one transition; system, machine (`/etc/simurvan`, `simurvan machine detect` at every boot) and user (`~/.config/simurvan`) layers through one loader; screens scaled from their real size; default apps (foot, fuzzel, Nautilus, Chromium, Neovim) and developer tools; doctor's `layers` and `apps` checks. Ticked when its ISO E2E passes on the exact head

### Phase 1E: next-generation ISO (ADR 0027)

Each item is its own PR with its own ISO E2E. Verified boot (F) lands only
if its probe passes. The 30-day count is not reset by this work.

- [ ] A. Repository hygiene: no wheels, bytecode or stray binaries in git; CI guard; `virt-firmware` pinned; `docs/ISO.md` current
- [ ] B. Installer phase machine, install journal, JSON events (`--events`, virtio-serial); ISO E2E decides on events
- [ ] C. Image install: the base system and the ISO's own packages as a tar on the ISO, minus the files the live root has (copied and checked at install), in the signed manifest and checked again before use; ISO E2E installs with no default route and nothing in the package cache; a changed image refuses the install (unit test); the build fails a release ISO of 8 GiB or more (ADR 0027 decision 3, amended; 2 GiB until 2026-12-18, ADR 0045)
- [ ] D. Rescue on the ISO: find, unlock, list snapshots, offline rollback, boot repair, doctor; ISO E2E recovers an unbootable install
- [ ] E. Encryption on by default, calibrated Argon2id, recovery key as text and QR typed back; battery and BitLocker preflight
- [ ] F. Verified boot: OVMF probe first; then own Secure Boot keys in Setup Mode (Microsoft CAs kept), signed slots, TPM2 unlock only behind it

## Phase 0 checklist

- [x] License, README, vision, architecture, ADRs 0001–0006
- [x] Keybinding grammar and v1 table
- [x] `system.toml` schema v1 with parser, validator, tests
- [x] `simurvan doctor` with injectable host and tests
- [x] `simurvan config path/check/init` with atomic writes and tests
- [x] Installer preflight + resumable step runner + tests
- [x] CI: fmt, clippy (pedantic, deny unwrap), tests, MSRV, shellcheck, Arch container
- [x] Create the GitHub org (`simurlabs`, 2026-11-29) and move the repositories (`simurlabs/os`, `simurlabs/pkgs`); the OS is named Simurvan
- [x] Package repository at `simurlabs/pkgs` (`REPO_URL` in `packaging/repo.conf`, the `PKGS_TOKEN` secret; ADR 0011)
- [x] First real run of `install.sh --dry-run` on an Arch VM (iso-e2e.yml, on the installed x86_64 system)
- [x] Visual language (Porcelain) and two themes with contrast tests
- [x] Installer ISO (alpha, pulled forward from phase 6 for VM testing)
- [x] First full install from the ISO in a VM (in CI; a manual install by Saman still to do)
