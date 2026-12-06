# 0059. The removable path keeps its own config, which only boots a kernel that booted

- Status: accepted (2026-12-06, Saman); audit fix SYS-05
- Date: 2026-12-06
- Amends: [0021](0021-limine-bootloader.md) (decision 5, the slots; the layout of the EFI partition), [0057](0057-a-failed-kernel-is-never-tried-twice.md) (decision 4, what the boot check does after the verdict)

## Context

ADR 0010 explains why nothing the fallback needs is ever overwritten on
FAT: a file renamed over when the power goes can point at freed
clusters. ADR 0021 then put the slot entries, the fallback itself, inside
`limine/limine.conf`. That file is rewritten during `simurvan update`
whenever a state fact changes the entries (ADR 0029: the command line,
the display fallback, the fallback initramfs), and by the undo that puts
it back. A power cut during that rename can leave a config Limine opens
but cannot use; then neither the current entry nor the armed slot boots,
and the slot exists for exactly that window (audit SYS-05).

Limine itself decides which file it reads. In the version Simurvan pins
(12.11.1, `packaging/snapshot.conf`), `init_config_disk` in
`common/lib/config.c` (lines 145-171 at tag v12.11.1) tries, on the
partition it was started from, `<directory of the Limine binary>/limine.conf`
first (or `/EFI/BOOT/limine.conf` when the firmware does not give that
directory), then `/boot/limine/limine.conf`, `/boot/limine.conf`,
`/limine/limine.conf` and `/limine.conf`. The first file that opens is
used; a damaged one is not skipped. Its CONFIG.md ("Location of the config
file") says the same. A Limine binary therefore cannot fall back from a
broken config to another one, but two copies of the binary in two
directories can read two different configs.

Simurvan already has two copies (ADR 0021): `/EFI/simurvan/BOOTX64.EFI`,
which the firmware entry starts, and `/EFI/BOOT/BOOTX64.EFI`, the
removable path the firmware falls back to or offers in its boot menu.
ADR 0057 promotes a new binary to the removable path only after a boot
through it proved it. The removable path is already the known-good copy
of the loader.

## Decision

1. **The removable path gets its own config.** `/EFI/BOOT/limine.conf`
   (`KNOWN_GOOD_CONFIG`) holds one entry: a slot (`simurvan-previous-a` or
   `-b`), copied from `limine.conf` as it was when written, with the
   same command line. Limine started from `/EFI/BOOT` reads it before any
   other name; the firmware entry's Limine, whose directory holds no
   config, keeps reading `limine/limine.conf` as before. The entry keeps
   the slot's name, so the boot check reads a boot through it as "the
   slot booted", exactly as a boot through the slot entry of the main
   config.
2. **It names only a kernel that booted.** It is written only after a
   trial is blessed, naming the slot the trial was armed on: that slot
   holds the kernel that ran when the update began. Until the first
   blessed trial it does not exist, and the removable path reads
   `limine/limine.conf` as before.
3. **It is never written while an update runs.** The boot check writes
   it, after the kernel's verdict, and not while `simurvan/armed` exists.
   The two configs are thus never being written in the same window: while
   `limine.conf` is renamed over, this one is untouched, and while this one
   is written, `limine.conf` is not.
4. **Its slot is never refilled.** An update fills the slot the
   known-good config does not name (`slot_to_fill`); a slot that is the
   default after a failed trial is not filled at all (ADR 0021 amendment).
   So the slot it names is always complete.
5. **A write that fails never holds back the verdict.** The blessing
   leaves `simurvan/known-good-pending` naming the slot; the config is
   written at once when it can be, otherwise the boot check says so, fails
   its unit, and tries again on the next boot, while the config before it
   stays (the ADR 0057 pattern).
6. **The way back is the firmware's.** A Limine that opened a damaged
   `limine.conf` does not start the removable path by itself. The person
   picks the disk in the firmware's boot menu (or the firmware falls back
   when the entry's binary cannot be loaded); that Limine boots the
   known-good slot. The kernel stays the one from before the last update,
   and the next update or `simurvan boot config` writes a new
   `limine.conf`.
7. **Secure Boot (ADR 0027 decision 6).** Simurvan refuses Secure Boot
   today and no config hash is enrolled, so nothing conflicts. If decision
   6 lands, each binary embeds the hash of the config it reads: the
   removable copy would carry the known-good config's hash, so promotion
   (ADR 0057) and this write would both re-enroll and re-sign that copy
   instead of copying the primary byte for byte. The probe of decision 6
   must cover that.

## Consequences

- A power cut while an update rewrites `limine.conf` no longer leaves a
  machine without a bootable entry, once one trial has been blessed.
- A machine whose firmware entry is lost (NVRAM reset) boots through the
  removable path, so it boots the known-good slot, not the newest kernel,
  until the entry is made again (`simurvan boot migrate` or the rescue
  medium's repair). This is the safe direction; doctor does not yet say
  it (follow-up).
- Unverified on firmware: that OVMF boots the removable copy with this
  config, and that a one-shot or default naming an entry this config lacks
  is ignored (Limine's `menu.c` leaves the first entry selected when the
  BLI variable names nothing it has). The Limine probe (`tests/limine/probe.sh`)
  should add that case.
- Tests: `limine::tests::a_damaged_limine_conf_still_leaves_a_config_that_boots_the_previous_slot`,
  `an_update_never_rewrites_the_known_good_config_or_its_slot`,
  `the_known_good_config_moves_only_after_a_blessed_trial` and
  `a_known_good_config_that_could_not_be_written_at_the_blessing_is_written_later`.
