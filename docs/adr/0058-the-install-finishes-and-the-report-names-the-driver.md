# 0058. A refused boot entry never stops the install, and the hardware report names the NVIDIA driver the plan gives

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (IM-01, IM-02)
- Date: 2026-12-06
- Supersedes: decision 4 of [0031](0031-firmware-boot-entry.md) (a refused entry beside another system stopped the install)
- Amends: [0042](0042-the-machine-says-what-it-needs.md) (the hardware report's NVIDIA wording, in its consequences)

## Context

**IM-01.** ADR 0031 decision 4 made a firmware that refuses Simurvan's
boot entry a note on a disk of its own, but a stop beside another system,
since the firmware may then pick the other system's EFI partition. The
stop came in step 10, after every file of the system was written, and it
said "Simurvan is installed" with the steps to add the entry by hand. What
it skipped was everything that comes after the entry: the first kernel
copy (`simurvan boot backup`), the hardware record (`hardware-plan.json`),
step 11's checks, both `sync`s, the installed mark, the factory snapshot
and the finished partition names (ADR 0054). A person who followed the
steps booted a system with no factory snapshot (`rollback --factory` and
the ISO's repair failed), no hardware record and nothing synced, on
partitions still named unfinished. Refusals are not rare: a full variable
store, an entry accepted but not kept, an EFI partition with no partition
GUID.

**IM-02.** ADR 0042 said that until H2 installs the plan, the hardware
report says the installer does not install NVIDIA's driver. H2 is built:
`hardware.toml` gives Turing and newer `nvidia-open` and Maxwell, Pascal
and Volta `nvidia-580xx` (ADR 0043, ADR 0053), and *What the install adds*
lists it. The report (`/var/log/simurvan/hardware.txt`, quoted by doctor
and bug reports) still said "no supported NVIDIA driver yet" and that CUDA
needs a driver the installer does not install. Two screens of the same
install disagreed about the same GPU.

## Decision

1. **A refused entry is a note in every case, and the install finishes.**
   On a disk of its own and beside another system alike, steps 10 and 11
   run to the end: kernel copy, hardware record, checks, syncs, installed
   mark, factory snapshot, finished partition names. Nothing about the
   entry can stop the install; the function that makes it returns no
   error to stop on.
2. **Beside another system the note says what to do.** It says the
   firmware kept no entry and why, that it may start the other system,
   that Simurvan is installed and the other system untouched, and asks
   the person to remove entries they no longer use in the firmware's setup
   and add one for `\EFI\simurvan\BOOTX64.EFI` on the Simurvan EFI
   partition. The note is on the finished screen. On a disk of its own the
   note stays as before: the disk's standard path starts Simurvan.
3. **The report names the driver the plan gives.** For an NVIDIA GPU the
   report reads the GPU's class from the table's `nvidia-driver` rows on
   the machine's architecture, the way the plan and `machine.txt` do
   (ADR 0053), so the two cannot disagree. A GPU the plan gives a driver
   is reported with its generation and driver (`nvidia-open` or the 580
   driver) and when it arrives: in the install when it can be downloaded,
   otherwise at the first boot with a network. The CUDA line says the
   driver Simurvan adds for that GPU runs CUDA.
4. **A GPU the plan leaves on nouveau keeps the old wording.** Kepler and
   older, ids on neither of NVIDIA's lists, and N1X and Turing-and-newer
   on aarch64 are still reported as having no supported NVIDIA driver, and
   their CUDA line still says the installer does not install it.

## Consequences

- Every install that writes its files ends whole: an entry the firmware
  refused never leaves a system without its factory snapshot, hardware
  record or finished partition names. The cost is that beside another
  system the next boot may start the other system until the person adds
  the entry; the note says how, and the removable path is not a fallback
  there, since it belongs to whichever EFI partition the firmware picks.
- Doctor's warning that only the fallback path is registered (ADR 0031)
  still reports a missing entry after the first boot.
- The hardware report and *What the install adds* name the same driver
  for the same GPU; a change to the table's NVIDIA rows changes both.
- Tests (`steps.rs`): a free-space install whose `efibootmgr --create`
  fails still returns Ok with the note, the boot backup, the hardware
  record, the installed mark, the factory snapshot and the finished names;
  a refusal is a note on a whole disk, beside another system and without a
  partition GUID. (`hardware.rs`): `10de:2504` names `nvidia-open` and no
  "does not install NVIDIA"; a Pascal GPU names `nvidia-580xx`; a Kepler
  GPU, and the same Turing id on aarch64, keep "no supported NVIDIA
  driver". Both fail on the code before this ADR.
- ADR 0031's other decisions (matching by partition, removing only
  Simurvan's stale entries, writing then reading back) are unchanged, as
  is ADR 0042's table and plan.

## Rollback

Reverting the code brings back the stop beside another system and the old
report wording; nothing installed needs changing. An install that finished
under this ADR with a refused entry stays finished; its missing entry is
still reported by doctor.
