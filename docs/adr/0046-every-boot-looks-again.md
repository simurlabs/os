# 0046. Every boot looks at the hardware again, and doctor says how the devices work

- Status: proposed (2026-12-04); decision 2 amended by [0065](0065-a-swapped-gpus-driver-waits-for-the-old-one-to-go.md) (a new row of an exclusive group waits while the old row's packages are installed)
- Date: 2026-12-04
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (the hardware table and its matcher; this is its step H3), [0045](0045-driver-cache-on-the-iso.md) (the rows left for the first boot with a network, `hardware-later`, `hardware-notice`), [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (the fallback initramfs), [0021](0021-limine-bootloader.md) (trial boots, kept modules), [0027](0027-image-install-rescue-and-verified-boot.md) and [ROLLBACK.md](../ROLLBACK.md) (snapshots and rollback)
- Measured: (nothing to measure on a virtual machine: no table row fires there, so the ISO E2E proves only that nothing changes; a hardware report from a real machine with a GPU added after the install is needed)

## Context

The install decides once what a machine's hardware needs (ADR 0042 H2) and
keeps the decision in `/var/lib/simurvan/hardware-plan.json`. A GPU put in
later, a Wi-Fi card swapped, or a disk moved to another computer was never
looked at again: the person would have to know that a driver is missing,
which one, and how to get it. ADR 0042 promised the plan "re-evaluated at
every boot" and "outcome verified", and left both for this step.

What the machine needs after the install already has one path (ADR 0045):
a row recorded `later` and `pending` is installed by
`simurvan-hardware-later` at the first boot with a network, through
`simurvan update --add` (its snapper pair, health check and undo), and the
desktop's `hardware-notice` and doctor's `hardware` check say what waits.
A second path would be a second set of failures to get right.

`simurvan doctor` said nothing about whether the devices a person uses
work: which driver the GPU runs on, whether videos are decoded by the GPU,
whether a sound card or the Wi-Fi came up, and whether the machine runs
the kernel that is installed.

## Principle

Saman (2026-12-04): Simurvan should be distinctive, very easy for the
person using it, and beautiful. New hardware is noticed by the computer,
not by its owner; a problem is said in words a person understands, with
the one thing to do.

## Decision

1. **The plan is made again at every boot.**
   `simurvan-hardware-check.service` (enabled by the package, only where a
   record exists) runs `simurvan hardware check --apply`: the same matcher
   and table as the install, read from `/sys` and `/proc`, against the
   install's record. A row that fires now and is not in the record is new
   hardware. It is not ordered before the login screen and never fails
   (`ExecStart=-`, and exit 0 with `--apply` on any problem): reading
   `/sys` takes milliseconds and can hold up nothing.

2. **New hardware goes the one way drivers already go.** A new row is
   added to the record exactly as the install records a row it left for
   later: `pending`, `later`, with why ("found at boot, after the
   install"), and marked `"found": "boot"` with the time; its packages
   join the decision's `later`. When one of them is not installed the
   check enables and starts `simurvan-hardware-later.timer`, which installs
   them through `simurvan update --add` at the first boot with a network,
   with the row's kernel arguments (ADR 0045, the update's cmdline fact).
   Nothing in this step installs anything. A row with packages of
   `[simurvan]` is recorded `pending` but not `later`, as the install
   records it; a row that only says something (a note) changes nothing and
   is shown; a recorded row that no longer fires is named, and its
   packages stay. A row is recorded once: the next boot finds nothing new.
   `hardware-plan.json` stays format 4: the new keys are additions every
   reader ignores.

3. **The person is told it is new hardware, once.** `hardware-notice`
   names rows found at boot as new hardware ("Simurvan found new hardware
   in this computer: it needs the NVIDIA graphics driver"), not as
   something the install medium lacked. It no longer says "Drivers
   installed" at every login after the install: rows stay `pending` in the
   record once installed, so it now checks pacman's database and says it
   once per install (`~/.local/state/simurvan/hardware-told`).

4. **doctor says how the devices work**, each a warning with a plain fix,
   never a failure (the machine runs without any of them):
   - `renderer`: every GPU has a driver; when NVIDIA's driver is installed,
     the NVIDIA GPU runs on it, not on nouveau ("restart to use it"); there
     is a render node for apps.
   - `video`: the GPU the desktop runs on has its VA-API driver (Intel's
     `iHD`/`i965`, Mesa's `radeonsi`, NVIDIA's `nvidia_drv_video`), else
     videos are decoded by the CPU, with the package to add.
   - `audio`: every sound device has a driver and a sound card came up
     (else: usually firmware, and where the kernel log says it), and
     PipeWire is installed.
   - `wifi`: a Wi-Fi card has its driver and firmware, and is not switched
     off (a key or switch, or turned off), with what to do; a Marvell card
     whose firmware waits points at the `hardware` check.
   - `kernel`: the running kernel is an installed one (not the kept copy
     an update left, ADR 0021: "restart to use the installed kernel"; a
     trial pending or failed says that instead), and no kernel package is
     held back with `IgnorePkg`.

   Where `/sys` cannot be read a check says "not checked" and passes. In a
   virtual machine a missing render node, video decoder or sound card is
   how the machine is, and passes.

5. **What was already there is not repeated.** The fallback initramfs and
   its Limine entry are the `fallback` fact of ADR 0035, said by doctor's
   `state` check with its fix (`sudo simurvan update`), and the boot check
   fails when an entry's files are missing; this decision adds nothing
   there. Snapshots: every install of a driver is `simurvan update --add`,
   between a snapper pre and post snapshot, undone with it; the boot check
   writes only the record. The record lives in `@`, so a rollback
   (`simurvan rollback`) brings back the record of that snapshot, and the
   next boot finds the hardware again: the same answer, never a conflict.

## Consequences

- A GPU, Wi-Fi card or camera added after the install gets its driver at
  the first boot with a network, with a snapshot to go back to, and the
  person is told in words what is happening; nothing to type.
- `simurvan hardware check` shows by hand what is new, without changing
  anything.
- doctor has five more lines; their wording is held by unit tests on
  recorded `/sys` trees (`devices.rs`, `kernel.rs`).
- Tests: the comparison on recorded machines (`hardware_boot.rs`: the same
  machine finds nothing, every virtual GPU of the ISO E2E finds nothing, an
  RTX card added waits for a network, a Pascal card waits for
  `[simurvan-nonfree]`, a note changes nothing, hardware taken out is only
  named); the command end to end on a test root (`tests/cli.rs`); the
  notice, the unit and every Simurvan unit's syntax
  (`tests/hardware_later_test.sh`).

## Risks

- **No real hardware has been through it.** A virtual machine fires no row,
  so the ISO E2E proves only that the boot check changes nothing there.
  A hardware report from a real machine with a GPU added after the install
  is needed before any of it is called verified (docs/HARDWARE.md).
- **A row's services and module lines** (resolved, no new decision:
  ADR 0045's later path as ADR 0029 builds a fact). The later path
  installed packages and wrote kernel arguments only; a row found at boot,
  or left for later by the install, that also enables a service
  (`thermald`) or writes module lines got its packages but not those. Now
  the update `simurvan-hardware-later` runs brings the rest of the row
  with its packages, inside the same snapshot pair, health check and undo:
  two more state facts, `modprobe` (`/etc/modprobe.d/simurvan-hardware.conf`
  written from every row in effect, in the text the install writes, then
  `mkinitcpio -P` so the initramfs carries it, as the install builds it
  after the file) and `services` (the later rows' services, only units the
  system has, as the install enables them; a unit the admin masked is
  kept). The install and the later path read a row through one module,
  `simurvan_system::hardware_rows`, and a unit test holds the two to the
  same result for every row of the table. A row with no packages at all
  (none in the table yet), or whose packages came another way, gets its
  kernel arguments, module lines and services from
  `simurvan-hardware-later` too: when `simurvan state` names one of those
  facts for the next update, it runs `simurvan update --state-only` (the
  same pair, health check and undo, no pacman, so no network), and the
  boot check enables its timer for such a row. No virtual machine fires a
  row, so the ISO E2E writes one into the record itself (the kernel
  chain's boots 12 and 13, `tests/e2e/hw-settings-guest.sh`) and proves
  the `modprobe` and `services` facts, the undo of a failed try and a
  rollback on a real install; a hardware report is still needed for a
  real device, as above.
- **A renamed row looks new.** A table that renames a row makes its id new
  on machines installed before; its packages are already installed, so
  nothing is installed and nothing is said, but the record grows by a row.
- **doctor reads files, not a running decoder.** `video` checks that the
  VA-API driver is there, not that a video plays through it (`vainfo` is
  not on every machine); `audio` checks the card and PipeWire, not that
  sound comes out.
