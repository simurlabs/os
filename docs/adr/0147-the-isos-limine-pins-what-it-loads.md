# 0147. The ISO's Limine pins what it loads, and its config is enrolled

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0021](0021-limine-bootloader.md), amendment of 2026-12-01 ("the
  ISO boots through Limine"): its *Checked* bullet (the ISO's Limine
  binaries are the pinned package's but for the enrolled config hash, no
  longer byte-equal) and what `tests/e2e/iso-esp.sh` does after it edits
  the ESP's config. Builds on [0025](0025-trusted-medium-and-hardware-report.md)
  and [0146](0146-the-medium-check-is-an-integrity-check-and-names-the-release-key.md)
  (the medium's manifest), [0026](0026-iso-boot-look.md) (the hidden
  menu). Edits none.
- Audit SH-21 (low), its boot part: "Add #blake2b hashes in limine.conf and
  `limine enroll-config` on the ISO's BOOTX64.EFI." The separate keys per
  role are ADR 0144 and 0145; publishing the release key's fingerprint
  somewhere other than GitHub is Saman's and still open.

## Context

The ISO starts Limine 12.11.1 (the pinned package) from its ESP image, and
Limine read `EFI/BOOT/limine.conf` and loaded the kernel and initramfs it
names with nothing to say whether they were the ones built. The medium's
signed manifest (ADR 0025, 0146) covers those files in the ISO 9660 tree,
but it is checked by the live system, which runs the kernel and initramfs
that were just loaded: a stick whose config or kernel was changed after the
build starts the changed one, and what the check then says is up to it.

Limine has two mechanisms for this (CONFIG.md "Paths", USAGE.md "Secure
Boot", `common/lib/config.c` and `common/lib/uri.c` of 12.11.1):

- A path can end in `#<BLAKE2b>`; a file that does not hash so is refused
  (`hash_mismatch_panic`, `yes` unless the config says `no`): Limine
  stops with a panic, from which a key returns to its menu, instead of
  starting the entry. A wallpaper that does not match is skipped.
- `limine enroll-config <binary> <BLAKE2b>` writes the config's BLAKE2b
  into the EFI binary (128 hex digits after the marker
  `++CONFIG_B2SUM_SIGNATURE++`). With one enrolled, Limine panics before
  it reads a config that hashes otherwise, with or without Secure Boot;
  with Secure Boot on it also requires a hash on every path. An enrolled
  config turns the menu's editor off unless the config sets
  `editor_enabled: yes` (forced off under Secure Boot).

Neither makes the medium authentic. Limine's binary is not signed and the
ISO is not booted under Secure Boot (ADR 0021, 0025 refuse it): whoever
changes the config, the kernel or the initramfs can also write a new hash
into the binary's 128 bytes, or put another binary there.

## Decision

1. **Every file the ISO's config names carries its BLAKE2b.**
   `iso/limine-iso.sh` writes each entry's `path:` and `module_path:` (the
   kernel and the initramfs, with the CPU microcode as its early archive;
   the ISO has no other loaded file) and the global `wallpaper:` as
   `boot():/<file>#<BLAKE2b-512>`, hashed from the tree mkarchiso's first
   pass left. It writes them after the last change to those files and
   before the medium's manifest is made, so the manifest covers the final
   config and binaries; nothing after `limine-iso.sh` touches them
   (`make-image.sh`, the manifest and mkarchiso's second pass only add
   files or write the image). The ESP image's copies of the kernel and
   initramfs are read back and must be the tree's (before this, that
   readback read the entries after `loader/` was removed and never ran).
2. **The config's BLAKE2b is enrolled in every Limine binary on the ISO**
   (`BOOTX64.EFI`, `BOOTIA32.EFI`), by the pinned package's own `limine
   enroll-config` (`/usr/bin/limine` of the live root, its version held to
   `snapshot.conf`'s `LIMINE`), into a copy: the package's files are left
   as they are. The copy is read back: it holds the config's hash and is
   the package's binary in every other byte. The same copies go into the
   tree and the ESP image. BIOS keeps syslinux (ADR 0021), which checks
   nothing; GRUB-based USB tools (`boot/grub/grub.cfg`, `loopback.cfg`)
   read the kernel and initramfs without Limine and check nothing either.
3. **The menu's editor stays on** (`editor_enabled: yes`): ISO.md tells
   people to add `nomodeset` at the ISO's menu, and what someone types at
   the keyboard is theirs, not a change to the medium. A config hash
   mismatch is never made a warning (`hash_mismatch_panic` is not set).
4. **Checked where it is built and where it boots.** `iso/build.sh` reads
   the ISO back: each binary the pinned one but for the enrolled hash,
   which is `limine.conf`'s, every file the config names pinned by its own
   hash (`iso/limine-hash.sh`, `limine_conf_pinned`), and the ESP's
   binary, config, wallpaper, kernel and initramfs the tree's. The ISO E2E
   edits the ESP's config to add its boot options (`esp_add_options`) and
   enrolls the edited config's hash in the ESP's binaries
   (`esp_enroll`, what `limine enroll-config` writes, for runners without
   the pinned program); the tree keeps the build's. On the live system it
   checks the tree's binary is the package's with `limine enroll-config
   --reset` and that its hash is the tree's config's, and that every path
   is pinned. The file-copy stick of the medium E2E boots the tree's
   enrolled binary and config unchanged. `tests/limine/hash-probe.sh`
   (Limine workflow) boots the pinned Limine on OVMF: an intact ESP boots;
   a config edited without re-enrolling, a kernel or an initramfs changed
   under its old hash start no kernel; each change with its hashes made
   again boots.
5. **The installed system is left as it is.** Its `limine.conf` is
   rewritten by `simurvan update`, `simurvan rollback`, the boot loader
   move and the recovery (`crates/simurvan-system/src/limine.rs`), its
   kernels and initramfs are replaced by pacman hooks before the config
   is, and Limine has no boot counting to fall back from a refused entry
   (ADR 0021 Context). Pinning there means enrolling both binaries
   (`EFI/simurvan`, the removable path) again on every config write and
   hashing kernels written by other steps; a cut between those writes
   would leave a machine whose Limine refuses its own config, where today
   the snapshot fallbacks start. It would also protect nothing that root
   on that machine cannot undo, the ESP being writable by it, and doctor's
   check that the binaries are the package's would have to change. Not
   done until Secure Boot (a signed Limine) gives it a point; then as its
   own ADR, with the update and rollback steps writing hashes and
   enrollment in one recoverable step.

## Consequences

- A stick whose `limine.conf`, kernel or initramfs was changed after the
  build, and whose Limine binary was not, no longer starts. On OVMF
  (`tests/limine/hash-probe.sh`, 2026-12-13): a changed config stops
  before any menu at "PANIC: !!! CHECKSUM MISMATCH FOR CONFIG FILE !!!
  ... System halted."; a changed kernel or initramfs at "PANIC: Blake2b
  hash for URI `boot():/...` does not match!", from which a key returns
  to the menu. The same holds for such files
  damaged on a flaky stick, which used to start and fail later.
- It is tamper-evidence, not authenticity: someone who changes the binary
  too (a hash in 128 bytes, or another binary) is not stopped, and
  nothing at boot says the ISO is Simurvan's. That is still the ISO's
  `.sig`, checked before it is written (`docs/INSTALL.md`). With a signed
  Limine and Secure Boot the binary becomes the one thing to trust, and
  the chain this ADR puts in place covers the config and every file it
  loads.
- The binaries on the ISO differ from the package's in 128 bytes. Any
  check that compared them byte for byte now resets the enrolled hash
  first (`iso/build.sh`, `tests/e2e/iso-live.sh`).
- Anyone who edits the ISO's config on purpose (a test, a custom kernel
  option baked into the stick) must enroll the new hash too:
  `limine enroll-config EFI/BOOT/BOOTX64.EFI "$(b2sum limine.conf | cut -d' ' -f1)"`
  in the ESP, or `esp_enroll`. A one-off option is typed at the menu.
- Open: whether Ventoy's normal mode, which can change what an ISO's
  loader reads, starts the ISO now; its GRUB2 mode reads `grub.cfg` and
  is not affected. No E2E boots a real Ventoy stick.

## Rollback

Drop the `#` hashes and the enrollment from `iso/limine-iso.sh`,
`editor_enabled`, the readback in `iso/build.sh`, the re-enrollment in
`tests/e2e/iso-esp.sh` and the live check in `tests/e2e/iso-live.sh`: the
ISO starts the package's binaries byte for byte again, as ADR 0021's
amendment of 2026-12-01 has it.
