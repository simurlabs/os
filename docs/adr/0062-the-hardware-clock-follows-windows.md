# 0062. Beside Windows the hardware clock keeps local time, and setting it never stops the install

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (IM-03, IM-04)
- Date: 2026-12-06
- Supersedes: the hardware-clock sentence of [0024](0024-disk-encryption-and-choices-by-keyboard.md) decision 2 ("the hardware clock stays in UTC (Windows' clock in local time is left to Windows, ADR 0023)")
- Amends: [0023](0023-dual-boot-free-space-and-boot-look.md) (its consequence on Windows' clock)

## Context

**IM-03.** ADR 0024 decision 2 kept the machine's hardware clock (the
RTC) in UTC and left Windows' clock "to Windows". Step 7 ran
`hwclock --systohc` in the new system, which has no `/etc/adjtime`, so
the RTC was written in UTC. Windows reads and writes the RTC as local
time. After an install beside Windows (ADR 0023), Windows started with
its clock off by the zone's offset: 3 h 30 min behind in Tehran. The
running system kept rewriting the RTC in UTC every eleven minutes while
it was synchronised, so correcting the time in Windows did not last.
Windows did nothing wrong: the RTC it found was no longer in its scale.
The installer already knew the RTC was in local time; it guesses the time
zone from that very offset (`regions::rtc_offset`).

**IM-04.** The same line ended in `?`. A machine with no usable RTC (some
virtual machines, boards with a broken RTC interrupt, boards with no RTC)
makes `hwclock` fail ("Cannot access the Hardware Clock via any known
method"), and the install failed at *Configure the system*, after the
disk had been erased. Setting the RTC is not needed for the system to
work: `systemd-timesyncd` sets the clock from the network.

## Decision

1. **Local time only when Windows is found.** The installer looks for
   other systems once, in step 7, before the clock is set (the same look
   that puts them in Limine's menu in step 10, ADR 0023 decision 3). When
   any EFI partition holds Windows Boot Manager
   (`\EFI\Microsoft\Boot\bootmgfw.efi`, found by place, not by name), the
   new system keeps the RTC in local time: `/etc/adjtime` says `LOCAL` and
   the RTC is written with `hwclock --systohc --localtime`. A note on the
   finished screen says so. This holds for an install into free space and
   for a whole disk when Windows is on another disk alike: what matters is
   that Windows starts on the same machine.
2. **UTC otherwise.** With no Windows found, `/etc/adjtime` says `UTC` and
   the RTC is written with `hwclock --systohc --utc`, as before. Other
   Linux systems and macOS keep the RTC in UTC; UTC needs no change at
   daylight saving.
3. **The scale is written whatever `hwclock` does.** `/etc/adjtime` is
   written by the installer itself before `hwclock` runs, so the new
   system's systemd keeps the RTC in the chosen scale even when `hwclock`
   could not write it.
4. **A failing `hwclock` is a note.** The install goes on; the note names
   `hwclock`, its message, and that the clock is set from the network once
   the new system is online.

## Consequences

- Beside Windows, both systems show the same time, and the RTC stays in
  local time while Simurvan runs. As with any local-time RTC, the clock
  is wrong for the hour after a daylight-saving change until one of the
  two systems has run once; Iran has kept no daylight saving since 2022.
- Changing the scale later is `timedatectl set-local-rtc 0|1`; nothing in
  Simurvan reads the scale besides systemd and `hwclock`.
- The ESP look moves from step 10 to step 7; step 10 uses its result. A
  partition that cannot be looked into is still left out, never a stop.
- `simurvan_system::limine::Chain::is_windows` tells Windows Boot Manager
  from any other loader by its path.
- Tests (`steps.rs`): a whole install with Windows on another disk writes
  `LOCAL` and runs `hwclock --systohc --localtime` after the look; the same
  install without Windows writes `UTC` and runs `--utc`; a failing
  `hwclock` finishes the install with the note and `/etc/adjtime` written.
  (`limine.rs`): only Windows Boot Manager is Windows. The first and third
  fail on the code before this ADR.

## Rollback

Reverting the code brings back the UTC RTC beside Windows and the stop on
a failing `hwclock`. A system installed under this ADR keeps `LOCAL` in
its `/etc/adjtime`; `timedatectl set-local-rtc 0` turns it back to UTC.
