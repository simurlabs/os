# 0059. The removable path keeps its own config, which only boots a kernel that booted

- Status: accepted (2026-12-06, Saman; decisions 9 and 10 2026-12-07, Saman); audit fix SYS-05
- Date: 2026-12-06
- Amends: [0021](0021-limine-bootloader.md) (decision 5, the slots; the layout of the EFI partition), [0057](0057-a-failed-kernel-is-never-tried-twice.md) (decision 2, which boot is a failed trial; decision 4, what the boot check does after the verdict)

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
   the slot's name and command line; what the boot check makes of a boot
   through it is decision 8.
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

8. **A boot through the known-good config is no verdict on a new
   kernel** (Saman, 2026-12-06 23:14 +0330). Firmware that lost or
   ignores its boot entry starts `/EFI/BOOT`, whose menu has one entry and
   no `simurvan-trial`: the one-shot names nothing there, Limine uses it
   up and boots the slot. Read as "the slot booted instead of the trial",
   that boot would record the new kernel as failed although it never
   started, and decision 2 of ADR 0057 would then never try it again. So
   the boot check first asks what this boot's menu offered: Limine
   12.11.1 publishes the entries of the config it read in the volatile
   `LoaderEntries` variable on every UEFI boot, before it reads the
   one-shot (`common/menu.c` 1932-1934, `common/lib/bli.c` 235), and the
   main config always has `simurvan-trial`. When Limine started the boot
   and the list lacks it, the trial is not judged: its marker stays, the
   one-shot is set again, and doctor says the machine booted through the
   removable path because the firmware lost or ignored its entry, so the
   trial waits for a boot through that entry. A list that is set but
   cannot be read is no evidence either way; since a failed trial cannot
   be taken back, that boot is not judged either, the one-shot is set
   again, and the boot check fails its unit saying why. If the one-shot
   cannot be set again, the trial marker records it (`oneshot=lost`) so
   the next boot, whose menu has the trial but not as the entry to start,
   is not judged either and sets it then. Without the variable, or when
   another loader started the boot, there is no such evidence and the
   boot is judged as before (replaced by decision 9). The kernel is never
   recorded as failed when it was never offered: the safe direction is
   waiting, because the known-good slot keeps booting meanwhile.

9. **A kernel is recorded failed only when Limine is proved to have
   offered it** (Saman, 2026-12-07 00:15 +0330). This replaces the last
   sentences of decision 8. A failed trial cannot be taken back, so the
   boot check records one only when both hold: `LoaderInfo` says Limine
   started this boot, and the `LoaderEntries` Limine published for it has
   `simurvan-trial`. Then a boot that started another entry is a failed
   trial, as before (the one-shot timed out on a panic, or someone chose
   another entry). Every other boot is no verdict, handled as in decision
   8 (marker kept, one-shot set again, nothing recorded failed) and named
   in the boot check and doctor:
   - another loader started it (systemd-boot left on the partition, or
     picked in the firmware's menu): "booted via another loader:
     `<LoaderInfo>`";
   - Limine started it but published no `LoaderEntries`. Limine has
     published that list since 12.7.0 (its ChangeLog for 2026-09-01), the
     same release that began starting a one-shot given as an identifier;
     a Limine without the list (a removable copy not promoted yet) could
     not have started `simurvan-trial` at all. With 12.11.1 the list is
     written on every UEFI boot, so its absence means the variable could
     not be written or read, which proves nothing either;
   - no `LoaderInfo` at all: UEFI, but no loader said who it is, or
     efivarfs cannot be read. Nothing shows Limine ran, let alone what its
     menu had. This is the case where proof is missing entirely, and it is
     not a verdict: judging it would record a kernel as failed on the
     absence of evidence, and if efivarfs is unreadable the boot variables
     the trial depends on are not trustworthy either;
   - not booted by UEFI: Simurvan's Limine is UEFI only, so it did not
     start this boot. The one-shot cannot be set then; the trial marker
     records that (`oneshot=lost`) and the boot check fails its unit
     saying why.
   The cost is that a machine that never boots through Limine again keeps
   the trial waiting; the previous kernel keeps booting, and doctor names
   the reason on every run. The old test that encoded "judged as before"
   (`without_loader_entries_or_through_another_loader_a_boot_is_judged_as_before`)
   was replaced by tests of this decision.

10. **Firmware that never uses its own entry again leaves the trial
    waiting** (Saman, 2026-12-07 00:15 +0330). If the firmware keeps
    starting `/EFI/BOOT` (an NVRAM reset lost the entry, or the firmware
    ignores its entries), the new kernel waits indefinitely and the
    known-good slot, the kernel from before, keeps booting. That is
    accepted. A restart alone changes nothing, and no Simurvan command
    makes the firmware entry on a machine already on Limine (`simurvan
    boot migrate` refuses there), so doctor's boot check warns with the
    exact fix: `sudo efibootmgr --bootorder` with the real entry numbers
    when Simurvan's entry exists but is not first; `sudo efibootmgr
    --create … --loader '\EFI\simurvan\BOOTX64.EFI' --label Simurvan`
    naming the EFI partition when the entry is gone; and, when the entry
    is already first, that this firmware does not use its own entries and
    the entry must be picked in its boot menu (or the firmware updated).
    The boot check's own message and doctor's kernel hint say that a
    restart alone does not bring the trial.

## Consequences

- A power cut while an update rewrites `limine.conf` no longer leaves a
  machine without a bootable entry, once one trial has been blessed.
- A machine whose firmware entry is lost (NVRAM reset) boots through the
  removable path, so it boots the known-good slot, not the newest kernel,
  until the entry is made again with efibootmgr or the firmware setup, as
  doctor says (decision 10; `simurvan boot migrate` refuses on a machine
  already on Limine, and the rescue medium's boot repair does not make
  firmware entries). This is the safe direction. A new kernel's trial
  waits meanwhile (decision 8), and doctor says why.
- A boot through another loader, or one with no proof of what Limine
  offered, never records a failed trial (decision 9); a kernel that never
  started is never kept from being tried.
- Unverified on firmware: that OVMF boots the removable copy with this
  config, and that a one-shot or default naming an entry this config lacks
  is ignored (Limine's `menu.c` leaves the first entry selected when the
  BLI variable names nothing it has). The Limine probe (`tests/limine/probe.sh`)
  should add that case.
- Tests: `limine::tests::a_damaged_limine_conf_still_leaves_a_config_that_boots_the_previous_slot`,
  `an_update_never_rewrites_the_known_good_config_or_its_slot`,
  `the_known_good_config_moves_only_after_a_blessed_trial` and
  `a_known_good_config_that_could_not_be_written_at_the_blessing_is_written_later`;
  for decision 8 `a_boot_through_the_known_good_config_is_no_verdict_on_the_new_kernel`,
  `a_boot_whose_menu_offered_the_trial_but_started_another_entry_is_a_failed_trial`,
  `loader_entries_is_read_whole_or_not_at_all`,
  `a_boot_whose_offered_entries_cannot_be_read_is_no_verdict_and_says_why`,
  `a_one_shot_that_could_not_be_set_again_keeps_the_next_boot_from_judging_the_trial`,
  and in doctor `boot::tests::a_boot_through_the_removable_paths_known_good_config_is_a_warning_that_says_so`
  and `kernel::tests::after_an_update_it_says_restart`; for decision 9
  `a_boot_through_another_loader_is_no_verdict_on_the_trial`,
  `a_boot_that_names_no_loader_is_no_verdict_on_the_trial`,
  `a_limine_boot_that_published_no_entries_is_no_verdict_on_the_trial`,
  `a_boot_not_started_by_uefi_is_no_verdict_and_says_the_one_shot_was_not_set`
  and doctor's `boot::tests::a_waiting_trial_a_boot_did_not_offer_is_said_to_wait_and_why`;
  for decision 10 doctor's
  `boot::tests::after_a_boot_through_the_removable_path_doctor_says_how_to_fix_the_firmware_entry`.
  The ISO E2E's failed-trial scenario (R) asserts the proof decision 9
  needs: `LoaderInfo` names Limine and `LoaderEntries` has `simurvan-trial`.
- Unverified on firmware: that Limine 12.11.1 on OVMF publishes
  `LoaderEntries` with the known-good config's single entry when started
  from `/EFI/BOOT`; the Limine probe should read it in that case.
