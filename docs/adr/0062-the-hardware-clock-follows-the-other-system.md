# 0062. Beside a system that keeps local time the hardware clock keeps local time, and setting it never stops the install

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (IM-03, IM-04)
- Date: 2026-12-06
- Supersedes: the hardware-clock sentence of [0024](0024-disk-encryption-and-choices-by-keyboard.md) decision 2 ("the hardware clock stays in UTC (the other system's clock in local time is left to that system, ADR 0023)")
- Amends: [0023](0023-dual-boot-free-space-and-boot-look.md) (its consequence on the other system's clock)

## Context

**IM-03.** ADR 0024 decision 2 kept the machine's hardware clock (the
RTC) in UTC and left the other system's clock "to that system". Step 7 ran
`hwclock --systohc` in the new system, which has no `/etc/adjtime`, so
the RTC was written in UTC. The system Microsoft's boot manager starts
(below: the local-time system) reads and writes the RTC as local time.
After an install beside it (ADR 0023), it started with
its clock off by the zone's offset: 3 h 30 min behind in Tehran. The
running system kept rewriting the RTC in UTC every eleven minutes while
it was synchronised, so correcting the time in that system did not last.
That system did nothing wrong: the RTC it found was no longer in its scale.
The installer already knew the RTC was in local time; it guesses the time
zone from that very offset (`regions::rtc_offset`).

**IM-04.** The same line ended in `?`. A machine with no usable RTC (some
virtual machines, boards with a broken RTC interrupt, boards with no RTC)
makes `hwclock` fail ("Cannot access the Hardware Clock via any known
method"), and the install failed at *Configure the system*, after the
disk had been erased. Setting the RTC is not needed for the system to
work: `systemd-timesyncd` sets the clock from the network.

## Decision

1. **Local time only when the local-time system is found.** The installer looks for
   other systems once, in step 7, before the clock is set (the same look
   that puts them in Limine's menu in step 10, ADR 0023 decision 3). When
   any EFI partition holds Microsoft's boot manager
   (`\EFI\Microsoft\Boot\bootmgfw.efi`, found by place, not by name), the
   new system keeps the RTC in local time: `/etc/adjtime` says `LOCAL` and
   the RTC is written with `hwclock --systohc --localtime`. A note on the
   finished screen says so. This holds for an install into free space and
   for a whole disk when that system is on another disk alike: what matters
   is that it starts on the same machine.
2. **UTC otherwise.** With no local-time system found, `/etc/adjtime` says `UTC` and
   the RTC is written with `hwclock --systohc --utc`, as before. Other
   Linux systems and most other systems keep the RTC in UTC; UTC needs no change at
   daylight saving.
3. **The scale is written whatever `hwclock` does.** `/etc/adjtime` is
   written by the installer itself before `hwclock` runs, so the new
   system's systemd keeps the RTC in the chosen scale even when `hwclock`
   could not write it.
4. **A failing `hwclock` is a note.** The install goes on; the note names
   `hwclock`, its message, and that the clock is set from the network once
   the new system is online.
5. **A look that fails is said, never kept quiet.** The policy stays: a
   search for other systems that fails (lsblk cannot list the partitions)
   finds no local-time system, so the RTC stays in UTC and Limine's menu holds
   Simurvan alone; an EFI partition that cannot be mounted for the look is
   left out. Neither is a stop. But a failed search is not "no local-time
   system here": the install writes a note with the error, that no other system
   is in the boot menu, that the clock stays on UTC, and what puts both
   right in Simurvan (`timedatectl set-local-rtc 1`, `simurvan boot
   config`). Each partition not looked into is named in a note with
   mount's error, saying that a system on it is not in the boot menu and,
   when no local-time system was found elsewhere, that one on it did not set
   the clock. `simurvan boot config` prints the same partitions as
   warnings.
6. **A partition still on the machine keeps its menu entries** (Saman,
   2026-12-07 01:29 +03:30). When `simurvan boot config` cannot look into
   an EFI partition whose systems are in Limine's menu (it does not mount,
   or lsblk no longer reads it as an EFI partition with a vfat file
   system) while lsblk still lists that partition, the menu keeps those
   entries as they were and the warning names the partition, the reason,
   and the entries kept. An entry goes only when lsblk no longer lists its
   partition. An entry is tied to a partition by the partition GUID in its
   `guid(<PARTUUID>):/` path, so no entry is kept for another partition,
   and no loader is listed twice. A partition that can be looked into is
   read afresh as before. The install has no menu to keep from: its EFI
   partition was just formatted.

## Consequences

- Beside the local-time system, both systems show the same time, and the RTC stays in
  local time while Simurvan runs. As with any local-time RTC, the clock
  is wrong for the hour after a daylight-saving change until one of the
  two systems has run once; Iran has kept no daylight saving since 2022.
- Changing the scale later is `timedatectl set-local-rtc 0|1`; nothing in
  Simurvan reads the scale besides systemd and `hwclock`.
- The ESP look moves from step 10 to step 7; step 10 uses its result. A
  partition that cannot be looked into is still left out, never a stop.
- `simurvan_system::limine::Chain::is_microsoft_boot_manager` tells Microsoft's boot manager
  from any other loader by its path.
- `simurvan_system::limine::other_systems` returns `Others` (the systems
  and the partitions it could not look into); `refresh_config` returns
  `Refresh` (whether it rewrote the config, and those partitions).
- Tests (`steps.rs`): a whole install with the boot manager on another disk writes
  `LOCAL` and runs `hwclock --systohc --localtime` after the look; the same
  install without it writes `UTC` and runs `--utc`; a failing
  `hwclock` finishes the install with the note and `/etc/adjtime` written.
  (`limine.rs`): only Microsoft's boot manager counts. The first and third
  fail on the code before this ADR.
- Tests for decision 5 (`steps.rs`): a whole install whose lsblk fails
  finishes with `UTC`, a menu without other systems and the note; one
  whose other EFI partition will not mount names it in a note. Both fail
  on the code before decision 5 (the notes were missing). (`limine.rs`):
  `other_systems` and `refresh_config` name the partition they could not
  mount.
- Tests for decision 6 (`limine.rs`): `refresh_config` keeps the boot
  manager's entry, once, when its present partition will not mount, and when lsblk
  sees no file system on it, and names the partition with the entries
  kept; it drops an entry whose partition lsblk no longer lists; a
  readable partition replaces its old entries with what is on it now. The
  two keep tests fail on the code before decision 6 (the entry was
  dropped).

## Rollback

Reverting the code brings back the UTC RTC beside the local-time system and the stop on
a failing `hwclock`. A system installed under this ADR keeps `LOCAL` in
its `/etc/adjtime`; `timedatectl set-local-rtc 0` turns it back to UTC.
