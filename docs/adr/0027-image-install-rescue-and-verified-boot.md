# 0027. Next-generation ISO: image install, rescue medium, verified boot

- Status: accepted (2026-12-01, Saman: "choose what install really needs and do it"); decision 6 stays proposed until its probe passes
- Date: 2026-12-01
- Amends: [0022](0022-native-installer.md) (how the installer writes the
  system), [0024](0024-disk-encryption-and-choices-by-keyboard.md)
  (encryption default, recovery key, TPM), [0025](0025-trusted-medium-and-hardware-report.md)
  (what the medium check covers, more preflight lines)
- Keeps: [0021](0021-limine-bootloader.md) (Limine), [0023](0023-dual-boot-free-space-and-boot-look.md)
  (Simurvan's own ESP), [0008](0008-rollback-by-subvolume-swap.md) (rollback by subvolume swap)

## Context
Saman asked (2026-12-01) for an audit of Simurvan's ISO and installer
against the third-party distro's ISO (read at `c6b2ca9`, MIT; used for comparison
only, nothing copied) and a design that goes past it.

What Simurvan has today (read from `main` at `2d6aa75`):
- Installer in Rust (`simurvan-install-core`, `simurvan-installer` TUI),
  typed plan, `--answers` and `--plan`; the disk is untouched until *Look
  again* is confirmed.
- System written by `pacstrap` from packages fetched ahead from the dated
  snapshot (ADR 0012, 0019): needs a working network to the archive mirrors
  for every install; in CI about 2 minutes plus downloads.
- Medium proves itself before any disk write: signed SHA-256 manifest of
  every file the install reads, *bad* verdict refuses the install (ADR
  0025); ISO E2E flips a byte and checks the target disk is unchanged.
- Hardware report and preflight (UEFI, Secure Boot state, SMART, GPU,
  firmware), saved to `/var/log/simurvan/hardware.txt`.
- Opt-in LUKS2 (argon2id defaults), no recovery key, no TPM, Secure Boot
  refused (a *stop* line).
- Dual boot into free space with Simurvan's own ESP: nothing is ever
  written to the other system's ESP; ISO E2E checks every foreign partition's
  SHA-256 is unchanged.
- Limine with two kernel slots, trial boot, boot check, update journal,
  rollback by subvolume swap, power-cut tests, `boot migrate`.
- Tests read `E2E-RESULT` lines from the serial console; QMP is used to
  type and take screenshots, never to decide pass or fail.
- No rescue mode on the ISO: recovering a system that does not boot is a
  manual shell procedure (docs/ROLLBACK.md).

Repository hygiene found in the audit:
- Ten Python wheels (6.5 MB, aarch64 builds of `virt-firmware` and its
  dependencies) were committed to the repository root by accident in
  `7f966da` (ISO E2E refuse scenario). Nothing reads them: the workflow
  runs `pip install --user virt-firmware` on x86_64, where these aarch64
  wheels could not even install. Five `__pycache__/*.pyc` files are
  tracked too. `.gitignore` has neither pattern.
- `docs/ISO.md` still says "whole disk only, no disk encryption", both
  untrue since ADR 0023 and 0024 landed.

### Comparison

| | Simurvan today | Third-party distro's ISO | Simurvan next (this ADR) |
|---|---|---|---|
| Installer language | Rust engine + Rust TUI, typed plan | Python orchestrator over archinstall + Bash builder, C image writer | Rust engine as an explicit phase machine with a JSON event stream; TUI stays the one frontend in phase 1 |
| How the system lands on disk | `pacstrap` from the network (pinned day) | pre-built btrfs image in squashfs, raw block write, new fsid, grow, reshape subvolumes, per-machine pacstrap delta from an offline mirror | `btrfs send` stream (zstd) received into the new filesystem as read-only `@factory`, `@` snapshotted from it; no raw write, no fsid rewrite, no resize; per-machine packages from the ISO |
| Offline install | no | yes | yes (base system and the per-machine packages Simurvan supports) |
| Medium check before the disk | signed manifest, every file, *bad* blocks install | SHA-256 of root image and mirror, background services | same as today, plus the root stream; already signed, theirs is not |
| Corrupt-medium test | yes, target disk hash unchanged | yes | yes, extended to the root stream |
| Encryption | opt-in LUKS2 | always LUKS2, Argon2id calibrated in background | on by default, calibrated Argon2id, recovery key (text + QR) that must be typed back |
| TPM2 unlock | no | no (their plan: not in v1) | only behind verified boot (decision 6); never PCR 7 alone on unsigned kernels |
| Secure Boot | refused | must be turned off | own keys when the firmware is in Setup Mode, Microsoft CAs kept; probe first (decision 6) |
| Dual boot | own ESP, foreign partitions hashed in E2E | free space, foreign entries checked in factory-reset test | unchanged; BitLocker detected and gated |
| Rescue from the ISO | no | factory reset on the installed system | Rescue: find, unlock, list snapshots, roll back, repair boot, doctor, all offline |
| Factory reset | no | `@factory` snapshot | `@factory` is the received image itself |
| VM test signal | serial `E2E-RESULT` lines, QMP for typing | QMP screendumps + OCR + keystrokes | typed JSON events over virtio-serial; screenshots kept as evidence only |
| Restore from `system.toml` | no | no (cidata autoinstall) | phase 2 (needs `simurvan apply`); phase 1 only carries the file over |

## Decision
1. **Repository hygiene first.** Remove the wheels and `.pyc` files,
   ignore `*.whl`, `__pycache__/`, `*.pyc`; a CI test refuses tracked
   wheels, bytecode and any file over 1 MiB outside `docs/assets/`. The
   E2E workflow pins `virt-firmware` to an exact version from a
   `tests/e2e/requirements.txt`. `docs/ISO.md` is corrected.
2. **The installer engine is an explicit phase machine.**
   `simurvan-install-core` gains a `Phase` enum (preflight, medium,
   partition, encrypt, receive, configure, boot, verify, finish) with
   allowed transitions only, a journal in `/run/simurvan/install.json`
   copied to `/var/log/simurvan/install.json`, and an event stream of JSON
   lines (`{"phase":…,"state":"start|done|fail","detail":…}`) to
   `--events FILE`, which the ISO points at the virtio-serial port
   `org.simurvan.install.0` when it exists. Resume is offered only where
   it is safe: after the disk is laid out, phases that are idempotent run
   again; a stop during partitioning or encryption goes back to *Where*
   and checks the disk anew. Tests decide on events, not on screens.
3. **Image install.** CI builds the invariant system (everything every
   Simurvan machine has, from the channel's pinned day) into a btrfs
   subvolume on a loop device, sets it read-only and writes
   `btrfs send | zstd --long` as `simurvan/root.btrfs.zst`, listed in the
   signed medium manifest. The image holds no machine identity: empty
   `machine-id`, no pacman keyring secret key, no SSH host keys, no user.
   The installer, after the medium verdict is *good*: makes the btrfs,
   streams `zstd -d | btrfs receive` into it as `@factory` (read-only),
   snapshots `@` from it, creates `@home @snapshots @log @pkg`, then does
   the per-machine part in the chroot: keyring init, microcode, GPU and
   firmware packages from the ISO's own package set, initramfs, user,
   locale, Limine and its slots, snapper. With no network the install
   still finishes; the first `simurvan update` moves it to the channel's
   current day. `simurvan rollback --factory` returns to `@factory`;
   `@factory` can be dropped to reclaim space. The ISO stays under GitHub's
   2 GiB per-asset limit, or the image work stops and says so.

   *Amended 2026-12-01 after measuring* (throwaway probe on the 2026/11/29
   snapshot): the whole root as one `btrfs send | zstd -19 --long` stream
   is 1.22 GiB, which takes the ISO (about 1.35 GB today) over GitHub's
   2 GiB limit for one release file. 1.37 GiB of the root's 2.36 GiB are
   files the live root holds byte for byte (mostly `linux-firmware` and
   kernel modules); the rest packs to 287 MiB. So the image is a tar, not a
   send stream: `simurvan/image/root.tar.zst` (xattrs and ACLs kept)
   without `/boot` and without those files, `boot.tar.zst` unpacked onto
   the ESP, and `shared.list` (SHA-256, mode, owner, size, modification
   time, path) of the files copied from the live root at install, each
   checked as it is written and given the built system's owner, mode and
   time. *Amended 2026-12-05:* the time was the live file's until the
   live root held another build of a package the image has (Arch's
   Plymouth under Simurvan's, ADR 0049): byte-identical data files, other
   build dates, and `pacman -Qkk plymouth` refused the install. The list
   is now format 2 (a header line, `<seconds>.<nanoseconds>` per file), and
   a list without the header is refused. Only regular files with one link, no extended attributes and
   at least 16 KiB are shared. The three files are in the signed manifest
   and checked again right before the install. The ISO's own packages are
   in the image, so step 9 downloads nothing. `@factory` and `rollback
   --factory` move to phase 1E item D (rescue), where they are used; the
   build fails an ISO of 2 GiB or more. Without the image (an ISO built
   with `SIMURVAN_ISO_IMAGE=0`, or the medium gone after a copy to RAM)
   the install downloads as before.
4. **Encryption by default, with a recovery key.** Encryption is preset
   on in the interactive installer and can be turned off on *Look again*.
   Argon2id cost is benchmarked in the background on the live system and
   capped so the initramfs can unlock on the machine's RAM. A recovery key
   (`systemd-cryptenroll --recovery-key`) is shown as text and as a QR
   code on the console; the person types its last group back before the
   install finishes. It is never written to the disk or a log.
   *As built (2026-12-02):* the preset is on *How* (No is one key away);
   cryptsetup's own Argon2id benchmark at luksFormat; the recovery key is
   8 groups of 6 digits from `/dev/urandom` in a second LUKS2 key slot
   (`luksAddKey` from a tmpfs file, PBKDF2 since it has ~159 bits), typed
   at the same passphrase prompt; *Done* shows it as text and QR and waits
   for its last group typed back.
5. **Preflight gains** AC power or battery above 30 %, BitLocker on any
   NTFS partition of the target disk (shown, and a *stop* for anything
   that would change Secure Boot keys), and the same checks as
   `simurvan doctor --preflight` from one shared module.
6. **Verified boot, only after a probe proves it.** Like the Limine probe
   of ADR 0021, a probe on OVMF with enrolled keys must first show, on the
   pinned Limine: a signed Limine with an enrolled config hash refuses an
   edited config; kernel/initramfs paths with hashes refuse a changed file;
   an unsigned UKI chainloaded through Limine is refused by firmware.
   Then, and only when the firmware is in Setup Mode: own keys made on the
   machine (`sbctl create-keys`, enrolled with `--microsoft` so the other system and
   GPU option ROMs keep working), the private key only on the encrypted
   root, every slot write in an update signed, failure points in tests.
   TPM2 unlock is offered only on such a machine and binds to PCR 7 plus a
   signed policy for the UKI; without verified boot it is not offered,
   because PCR 7 alone does not cover an unsigned initramfs on the ESP.
   A firmware not in Setup Mode keeps today's *stop* line with the steps
   to clear the keys. If the probe fails, this decision stays proposed and
   no Secure Boot code lands.
7. **Rescue on the ISO.** At boot the live system looks for Simurvan
   installs (LUKS label `Simurvan`, btrfs label `simurvan`). If one is
   found, the first screen offers *Install* and *Rescue*. Rescue: unlock
   (passphrase or recovery key), mount by name, list snapshots with the
   update journal's words and dates, roll back one (ADR 0008 swap, done
   offline against a root prefix), repair the boot (Limine binary, config,
   slots from the snapshot's `/boot` copy), run doctor offline, and save a
   report. Nothing is written until the person confirms the summary.
8. **Tests.** ISO E2E gains: an offline install with the network cable
   pulled (`-nic none`); the corrupt-medium test on the root stream; a
   rescue test (an installed system made unbootable, recovered from the
   ISO, boots); an encrypted install unlocked by the recovery key; the
   existing dual-boot hash test with a BitLocker signature fixture. Install
   time is recorded per run.
9. **Not in phase 1.** Rebuilding a machine from `system.toml` needs
   `simurvan apply` (phase 2); in phase 1 the installer only accepts a
   `system.toml` (path, or a stick labelled `SIMURVAN-CFG`), validates it
   and copies it to the new user. A Quickshell installer and live-to-disk
   handoff wait for phase 3, on top of the event stream of decision 2.
   XBOOTLDR is not adopted: Simurvan's own ESP (ADR 0023) already writes
   nothing to the other system's ESP, which XBOOTLDR would not avoid for the loader.

## Consequences
- Installs work without network, which matters most where the archive
  mirrors are slow or filtered, and take minutes instead of downloads.
- The ISO grows by the image (size measured in the first image PR).
- CI needs a privileged step (loop device, btrfs) to build the image;
  GitHub's runners allow it with `sudo`.
- Every phase lands as its own draft PR with its own E2E; the order is
  A hygiene, B phase machine and events, C image install, D rescue,
  E encryption default and recovery key and preflight, F verified boot
  (probe first). Each one is useful on its own.
- Phase 1's 30-day count is about the installed system, not the
  installer: it continues on the machine already installed, no reinstall.
  `v0.1.0` ships the installer that is on `main` and green in ISO E2E on
  the day the count ends.

## Rollback
Each part is separate. The image install keeps the `pacstrap` path as the
fallback until two releases pass with the image; installed systems do not
depend on how they were installed. Rescue is read-only until confirmed.
Verified boot is per machine and documented to undo (`sbctl` reset with
Setup Mode, encryption keyslots kept).

## Amendment (2026-12-18): the ISO's size bound

Decision 3's "the build fails an ISO of 2 GiB or more" was GitHub's limit
for one release file. The release ISO is on archive.org since ADR 0174, and
the build now fails a release ISO of 8 GiB or more, a safety cap against a
build that ran away (ADR 0045, amendment of 2026-12-18). The text of
decision 3 is left as it was.
