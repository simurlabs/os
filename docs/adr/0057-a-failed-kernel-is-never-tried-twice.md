# 0057. A kernel whose trial failed is never tried again, and its verdict never waits on the Limine binary

- Status: proposed (2026-12-06); bug fix found by the 2026-12-06 code audit (SYS-01, SYS-02); amended by [0059](0059-the-removable-path-keeps-a-known-good-config.md) (the removable path's own config; decision 8: a boot that never offered the trial is not a failed trial)
- Date: 2026-12-06
- Amends: [0021](0021-limine-bootloader.md) (decision 6, the trial boot, and its amendment of 2026-11-30)

## Context

ADR 0021 boots a new kernel once, as a trial, while the slot with the
kernel from before the update stays the default. `simurvan boot check`
confirms the trial once it has booted, or records `simurvan/trial-failed`
when the firmware came back through the slot. Its amendment says a failed
trial is answered by the next kernel that boots as a trial.

Two things broke that.

**The same kernel was tried again.** After a failed trial the current
entry still holds the kernel that failed, and the slot still holds the one
before it. `disarm`, at the end of every update, called the boot "changed"
whenever the current entry's files differ from the slot's, so it armed a
trial again, even for an update that brought nothing new, and for every
state-only run. The next reboot started the failed kernel again. A trial
that hangs (ADR 0021: it "still needs a hand on the power button") hung
again after every update.

**The verdict waited on the Limine binary.** `boot_check` first promoted a
new Limine binary to the removable path (`EFI/BOOT/BOOTX64.EFI`) and
returned its error before looking at the trial. A full or failing EFI
partition then kept every trial undecided for good: the one-shot was used
up, the slot stayed the default, the marker stayed, and the machine ran
the previous kernel after every update with only a failed unit to show.
The binary has nothing to do with whether the kernel booted.

## Decision

1. **A failed trial records what failed.** `simurvan/trial-failed` keeps
   its first line (what booted instead) and names each file of the current
   entry that failed: its name, length and a content hash, one line each.
2. **That kernel is never tried again.** At the end of an update, when the
   current entry's files are exactly the ones that failed, no trial is
   armed: no one-shot, no `simurvan/trial`. The slot that booted stays the
   default and the failure stays on record (doctor keeps saying so, with
   the way back). A different kernel, initramfs or microcode is a new
   kernel and gets its trial as before; when it boots, the failure is
   answered and its record goes.
3. **A record from before this decision names no files.** It never blocks
   a trial: the next update arms one, as before, and if that fails too the
   new record names its files.
4. **The verdict comes first, the binary after it, each on its own.**
   `boot_check` decides only the kernel. `simurvan boot check` then
   promotes a pending Limine binary as a separate step; its failure is
   said and fails the unit, and the binary stays pending for the next boot,
   but the kernel's verdict is already made.
5. **The hash is not a security boundary.** Whoever can write the EFI
   partition is root already. A short non-cryptographic hash only tells
   our own files apart; a collision would keep the previous kernel the
   default, which still boots, and doctor still reports the failure.

## Consequences

- An update with nothing new after a failed trial changes nothing at boot;
  no reboot hangs on the same kernel twice.
- A full EFI partition can still keep a new Limine from the removable
  path, but never a kernel from its verdict.
- Tests: `limine::tests::the_kernel_whose_trial_failed_is_never_tried_again`,
  `a_failure_marker_without_files_never_blocks_a_trial` and
  `a_failing_limine_promotion_never_holds_back_the_verdict`; the ISO E2E
  (`iso-guest.sh`, R2) runs an update with nothing new after the failed
  trial and checks that no trial is armed.
