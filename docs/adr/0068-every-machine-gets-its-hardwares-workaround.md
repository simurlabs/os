# 0068. Every machine gets its hardware's workaround, said and undoable

- Status: accepted (2026-12-07, Saman: every hardware gets a workaround; Broadcom `wl`, the Apple T2 and Surface kernels, and fwupd as below; the seven questions decided 17:41 +0330, "agreed, but it must be done with a guarantee", see Decided questions); implementation: the harness (decision 7) is built in the first of the four pull requests (decision 8), with doctor warning on a row whose note says hardware does not work (Saman, 2026-12-07 22:09 +0330); Broadcom `wl` (decision 3) in the second, with its five harness machines; the kernels and fwupd pending. Amended by [0073](0073-a-kernel-whose-wl-does-not-build-waits-alone.md) (decision 3: a kernel whose `wl` does not build is held back alone, the rest of the update goes in; `wl`, `dkms` and the headers wait for the first boot with a network, not in the driver cache)
- Date: 2026-12-07
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (the hardware table and its matcher), [0043](0043-simurvan-nonfree.md) (`[simurvan-nonfree]`; decision 6, a kernel update waits for its modules), [0044](0044-the-table-is-held-to-the-kernel.md) (every id the kernel drives is decided), [0045](0045-driver-cache-on-the-iso.md) (the driver cache, the first boot with a network), [0046](0046-every-boot-looks-again.md) (the boot check, doctor's device checks), [0053](0053-each-nvidia-gpus-driver-class-on-the-machine.md) (Secure Boot: the machine-local key, decided and not built), [0021](0021-limine-bootloader.md) and [0057](0057-a-failed-kernel-is-never-tried-twice.md) (the trial boot; a failed kernel is never tried twice), [0059](0059-the-removable-path-keeps-a-known-good-config.md) (no verdict without proof the trial was offered), [0067](0067-a-damaged-hardware-record-is-made-again-at-boot.md) (the record made again at boot), [0012](0012-dated-arch-snapshots.md) (the dated snapshot), [0033](0033-keyboard-before-unlock.md) (the passphrase prompt)
- Supersedes: decisions 6 (Surface touch and Apple T2 stay notes) and 7 (Broadcom Wi-Fi is its own step) of [0047](0047-brand-hardware-rows.md); this is the decision both asked for
- Amends: [0042](0042-the-machine-says-what-it-needs.md) decision 1 (the table gains an `acpi` condition), [0021](0021-limine-bootloader.md) decision 3 (the config lists a second kernel on the machines of decision 4)
- Measured: the harness's three machines, their claims seen by a guest's Linux (DMI, CPU, PCI over vfio-user, ACPI ids, a battery) on QEMU 10.2.1 and 11.1.3 under TCG, and their expectations held to the table and doctor by `cargo test`; the install and boot on CI's KVM are the pull request's ISO E2E run. Real hardware is never claimed as tested (decision 9).

## Context

ADR 0042 made the machine say what it needs, and ADR 0044 made every id the
snapshot's kernel drives a reviewed decision. Three kinds of hardware were
still left with a note and nothing else:

- **Apple T2 Macs.** The `apple-t2` row matches the T2 by PCI id
  (`106b:1801`, `106b:1802`) and says that the internal keyboard, trackpad
  and sound will not work: they go through the T2, which needs the t2linux
  kernel's `apple-bce`. The snapshot's `linux` does not have it (ADR 0047).
  A Mac whose keyboard does not work cannot answer a question in
  `simurvan doctor`, so a workaround that waits for the person to opt in
  never reaches them.
- **Microsoft Surface.** The `microsoft-surface` row (DMI `Microsoft
  Corporation`, `Surface*`) says touch and pen need `iptsd` and the
  linux-surface kernel. The snapshot's `linux` has the Surface Aggregator
  Module's drivers (ACPI `MSHW0084`, `surface_aggregator` in mainline), the
  keyboard and battery drivers on it, but no touch driver. Which Surface
  models need the linux-surface kernel for their keyboard or trackpad is
  not recorded anywhere in this repository.
- **Broadcom Wi-Fi that only `wl` drives.** BCM4360, BCM4352 and their
  kin have no in-kernel driver that works for them; the kernel's `bcma`
  binds their PCI id and nothing comes up. The coverage data (ADR 0044)
  reads `drivers/net/wireless` only, where `brcmfmac` has Broadcom's
  PCI ids; `bcma` (under `drivers/bcma`) is outside its scope, so these
  chips are neither a row nor a coverage decision today: the one silent
  gap of the table. `broadcom-wl-dkms` is in Arch's `extra` (live check
  2026-12-07: 6.30.223.271-50, license `custom`, depends on `dkms`; no
  prebuilt `broadcom-wl` exists any more). Simurvan has never built a
  module on a person's machine (ADR 0047 decision 7), and ADR 0043 rejected
  DKMS for NVIDIA.

And firmware updates: `fwupd` is not installed. It is in Arch's `extra`
(2.1.10-2, LGPL-2.1-or-later) and depends on `passim`, a local cache
that shares files with other machines on the network. Firmware from the
LVFS fixes real bugs, but fetching its metadata and sending reports tells
a server which machine this is.

Saman decided all of this on 2026-12-07 (15:05 and 17:31 +0330): every
hardware gets a workaround, said and undoable, never a silent fallback and
never a silent block. At 17:41 he decided the seven questions the first
draft left open ("agreed, but it must be done with a guarantee"); they are
folded into the decisions below and listed under Decided questions.

The third-party distro's ISO (read 2026-12-07) was read for what these
machines need and how it goes wrong; nothing of it is taken. It boots
`linux-t2` as a second live kernel on Macs, installs the DKMS `wl` on the
installed system, and handles x86 Surfaces not at all. Its way of making a
virtual machine claim hardware it lacks gave the idea of decision 7; the
harness is our own.

## Decision

1. **Every hardware gets a workaround; nothing falls back or blocks
   silently.** For every device the table recognises, the plan gives one
   of: what makes it work (packages, a kernel, kernel arguments, module
   lines, services), or, where nothing does yet, a note that says what
   does not work and the nearest thing the person can do (an external
   keyboard, a USB Wi-Fi adapter or a phone shared over USB, a cable).
   "Nothing" is never an answer: a chip the kernel binds and no row or
   coverage decision names is a failing test, as ADR 0044 holds for the
   kernel's own drivers, and the Broadcom chips above become a row.
   Whatever a row does that fails (a package that cannot be fetched, a
   module that does not build or cannot be signed, a kernel whose trial
   fails, a firmware update refused) is written to the record with its
   reason and said by doctor with the one thing that clears it. Nothing
   is skipped without a line saying so, and no hardware ever stops an
   install or an update without saying why and what to do.

2. **Detection is the one table, now with ACPI.** The detection table is
   ADR 0042's: `system/usr/share/simurvan/config/hardware.toml`, compiled
   into `simurvan-install-core` (`include_str!`) and matched in Rust by
   `hardware_plan`. It already keys on PCI vendor:device (and class and
   bound driver), DMI (`sys_vendor`, `product_name`, `product_family`,
   `product_version`, `board_vendor`, `board_name`), USB, the CPU and a
   battery. No second table is written, in Rust or anywhere else.
   - It gains one condition, `acpi`: a list of ACPI hardware ids, read from
     `/sys/bus/acpi/devices/*/hid`; it matches when the machine has any of
     them. The recorded-machine format (`fake::machine`) gains an `acpi`
     line so the tests can say a machine has one. `Table::problems` checks
     that an ACPI id has the form ACPI gives it.
   - Every pick is unit-tested on recorded machines, the plan asserted
     exactly, as ADR 0042 does: the row that fired and each line of why.
   - Each pick is in `hardware-plan.json` with its reason, as it is today:
     a row's `reason`, its `because` lines (`pci 0000:02:00.0
     [14e4:43a0]`, `dmi sys_vendor=Apple Inc.`, and now `acpi MSHW0084`),
     its status and its `why`. A pick that failed keeps the failure and
     its reason in `why`. The record's `format` stays 4: what is added are
     keys every reader ignores.
   - `simurvan doctor`'s `hardware` check names each row in effect, the
     evidence that made it fire, and, for each one that failed or waits,
     what happened and the one command or action that clears it. Today
     it says only that a plan is on the machine; each pull request of
     decision 8 makes it name the rows that pull request adds or changes,
     and the harness pull request does it for the rows that exist already.

3. **Broadcom `wl` only where the chip needs it.**
   - A row, `broadcom-wl`, fires only on a Broadcom PCI id that `wl`
     drives and no in-kernel driver of the snapshot drives: the ids are
     those of the `wl` module's own aliases, read from the package on the
     snapshot, less those `brcmfmac` claims by PCI id in the coverage
     data. `brcmsmac` and `b43` claim no PCI id: they bind cores behind
     the `bcma` and `ssb` buses, and `bcma` itself binds the chips `wl`
     drives (`14e4:43a0` among them), so a PCI-id subtraction cannot see
     them. The Broadcom pull request defines from the snapshot's kernel
     which of `wl`'s ids a `bcma` core driver (`brcmsmac`, `b43`) really
     drives, records each such id as a reviewed decision in the coverage
     data, and fires the row only on the ids left. Any other Broadcom
     chip gets the kernel's driver and no `wl`. The row gives `broadcom-wl-dkms` with `dkms` and
     the headers of each kernel installed on the machine.
   - `broadcom-wl-dkms` comes from Arch's `extra` on the snapshot, like
     any official package, unmodified and with its license as Arch ships
     it. It is not mirrored into `[simurvan-nonfree]`: that repository is
     published for `testing` only (ADR 0043 decision 7), so a mirrored
     `wl` would bar the machine from `stable`.
   - The module is built on the machine by DKMS, for every kernel the
     machine has, inside the snapshot pair of the install or update that
     brings the package or a kernel. After the transaction the step checks
     that a `wl` module exists for each installed kernel; when the
     machine-local Secure Boot key exists (decision 6), that each is
     signed with it, as NVIDIA's modules are.
   - A build or signing that fails is never silent: the step says it, the
     record keeps it, doctor's `wifi` and `hardware` checks show the
     error, the kernel it failed for, and what to do; the hardware notice
     (ADR 0045) says the Wi-Fi waits and asks for a cable or a phone over
     USB.
   - **A kernel update whose `wl` module does not build is held back**, as
     ADR 0043 decision 6 holds a kernel back for NVIDIA's modules: when
     the module does not build for the new kernel (or, once the key of
     decision 6 exists, cannot be signed), the update changes nothing,
     and says why and what clears it. The machine never boots a kernel
     without its Wi-Fi driver.

4. **Apple T2 and Surface kernels, installed on detection, the stock
   kernel kept.** Their keyboard and trackpad may need them, so they are
   never opt-in.
   - Detection: the T2 by DMI `sys_vendor` `Apple Inc.` **and** the T2's
     own evidence, its PCI ids `106b:1801`/`106b:1802` (an ACPI id is added
     only once one is read from a recorded T2 machine; none is assumed
     here). The Surface by DMI (`Microsoft Corporation`, `Surface*`) and
     ACPI (`MSHW0084`, the Surface Aggregator Module, from mainline's
     `surface_aggregator`): either one is enough, and every Surface so
     detected gets `linux-surface`, whatever its model.
   - The row gives the hardware's kernel (`linux-t2`, `linux-surface`),
     its headers, and the kernel arguments its project documents for it
     (t2linux's Arch guide gives `intel_iommu=on iommu=pt pm_async=off`;
     each argument held to the table's one-value rule). It reaches the
     machine the way every driver does: in the install when the medium or
     the network has it, else at the first boot with a network
     (`simurvan-hardware-later`, `simurvan update --add`, ADR 0045).
   - **The stock kernel stays installed, as a verified fallback slot.**
     Arch's `linux` is never removed. A slot holds the stock kernel's
     files that last booted this machine, and the Limine config always
     lists it, whatever the slots hold after later updates: two updates
     on the hardware kernel never push the stock kernel out. This amends
     ADR 0021 decision 3 (the config's fixed list of entries) on these
     machines only; every other machine's config is unchanged.
   - **The switch is a trial.** The first boot of the hardware kernel goes
     through the trial path of ADR 0021, with ADR 0057's rule: a kernel
     whose trial failed is never tried twice, its files named in
     `trial-failed`, and ADR 0059's: no verdict without proof Limine
     offered the trial. A failed trial leaves the stock kernel the
     default, said by doctor and by the notice, which also says that the
     internal keyboard may not work on it and an external one does.
   - **Both kernels are covered by rollback.** The ESP copy in every
     snapshot (`boot.rs`) holds both; `simurvan rollback` brings back
     both, and an update that changes either is a trial for that one.
   - Both are signed with the machine-local key when it exists
     (decision 6), the same as the stock kernel.
   - **Simurvan builds both kernels.** Neither is in Arch's repositories
     (live check 2026-12-07). CI builds each from a pinned upstream
     commit of its patch set (t2linux for `linux-t2`, linux-surface for
     `linux-surface`), every source checked by hash, and publishes it in
     `[simurvan]` and its Codeberg mirror (both kernels are GPL), signed
     with the repository key. Machines never read an upstream repository.
   - **A new patch-set version moves only by a pin bump.** The pin moves
     by a reviewed pull request, tested like any kernel change; it never
     moves with the weekly snapshot on its own.
   - **NVIDIA on a machine with a hardware kernel uses DKMS.** There the
     driver is Arch's `nvidia-open-dkms`, or a DKMS build of the 580 class
     for the GPUs ADR 0053 gives it, built for every installed kernel and
     signed with the machine-local key once it exists. A build that fails
     holds the kernel update back, as for `wl` (decision 3). This narrows
     ADR 0043's rejection of DKMS to the machines it was written for:
     on the stock kernel alone, NVIDIA's modules stay prebuilt.
   - **The installer on a T2 Mac.** The live ISO carries `linux-t2` as a
     second boot entry for T2 Macs only if the ISO's size, measured on CI
     in the pull request that adds it, stays inside ADR 0045's margin
     (64 MiB under 2 GiB). Otherwise the ISO's T2 notice and the docs say
     plainly that the installer, and an encrypted install's passphrase
     prompt (ADR 0033), need an external USB keyboard. The pull request
     records the measured size either way.

5. **fwupd installed, and silent on the network until the person says
   yes.**
   - `fwupd` is in the base set.
   - No network contact without the person's explicit consent: no LVFS
     metadata refresh (`fwupd-refresh.timer` not enabled, no remote
     refreshed by Simurvan), no peer sharing over the local network
     (`passim` not started, fwupd's peer policy set to share nothing), and
     reports off (never sent automatically, and not offered until consent
     is given). The exact keys are read from the snapshot's fwupd and
     passim in the pull request that builds this, and a test holds them.
   - Consent is asked in words, once, by doctor's hint or the settings:
     what is sent (which machine and firmware this is, to the LVFS), what
     comes back, and that it can be turned off again. Until then doctor
     says firmware updates are off and how to turn them on. Reading the
     firmware versions on the machine (`fwupdmgr get-devices`) needs no
     network and works from the start.
   - A firmware update is applied only by the person, after a snapshot
     like any system change; what fwupd cannot undo (firmware already
     flashed) is said before it is applied.

6. **Secure Boot: the machine-local key, when it exists.** Saman decided
   (2026-12-04, ADR 0053) that a key of the machine's own signs the boot
   files and NVIDIA's modules, never a silent block. It is not built: the
   install still stops with Secure Boot on (ADR 0025), and the key's own
   ADR comes with the step that builds it. This ADR adds to that step's
   scope the `wl` module (decision 3) and the two hardware kernels with
   their modules (decision 4). Until it lands, every machine of this ADR
   runs with Secure Boot off, as every Simurvan machine does, and doctor
   says so. A signing that fails once it exists is said, never skipped.

7. **CI proves the picks on a VM that claims the hardware.** Our own
   harness, run beside the ISO E2E on every pull request that runs it
   (the paths `iso-e2e.yml` names, which include `crates/`, `system/`,
   `iso/` and `packaging/`, and the harness's own files): a QEMU machine
   given the hardware's identity (DMI through `-smbios` type 1 and 2, PCI
   vendor:device:class ids the guest sees on its bus, ACPI hardware ids
   through an extra ACPI table, the CPU's vendor, family and model), one
   machine per pick: a T2 Mac, a Surface with `MSHW0084`, a `wl` Broadcom
   chip, a Broadcom chip the kernel drives, and a machine that should get
   none of them. It asserts what detection picked: the rows in
   `hardware-plan.json` and their `because` lines, the packages installed
   or queued, the kernel trial armed and its verdict, the fallback entry
   present, doctor's words. It never asserts that a driver drives a
   device: no device is behind a claimed id. How the fake PCI device is
   made is the harness pull request's to choose and to show working on
   CI's QEMU.

8. **In this order, one pull request each:** the harness (decision 7)
   first, so each later pull request proves its picks in the VM; then
   Broadcom `wl` (decision 3); then the T2 and Surface kernels (decision
   4, with the `acpi` condition of decision 2); then fwupd (decision 5).
   Each from current `origin/main`, each with the full local checklist
   and the ISO E2E green on its exact head before it is opened for
   review. The guarantee is that proof: every pick and every path is
   held by a regression test seen to fail before the change, and by the
   harness VM run and the ISO E2E on the exact head of its pull request;
   real hardware is not part of it (decision 9).

9. **Honest about what is proved.** These rows are *matched*, never
   *verified*, until a hardware report from a real machine says so
   (`docs/HARDWARE.md`). The harness proves the picks and the paths
   (install, queue, trial, rollback, doctor), not the hardware. Nothing
   in a pull request, a CHANGELOG entry or a release note says a T2 Mac,
   a Surface or a Broadcom card was tested.

## Consequences

- A Mac with a T2 gets a kernel that drives its keyboard and trackpad
  without the person asking, and keeps the stock kernel to boot when that
  kernel fails. A Surface gets its kernel by the same path. A `wl`
  Broadcom card gets a working module or a clear error. Every machine's
  firmware versions are readable, and updates are one consent away.
- The table's format gains `acpi`; the recorded-machine format gains an
  `acpi` line. `hardware-plan.json` stays format 4.
- `[simurvan-nonfree]` is unchanged: `wl` comes from `extra`, so a `wl`
  machine can run `stable`.
- Simurvan builds a module on a person's machine for the first time. What
  ADR 0043 feared for NVIDIA, a kernel without its driver, cannot happen:
  a kernel update whose module does not build is held back (decision 3),
  which on a `wl` machine means the kernel waits until the module builds.
- CI builds two more kernels, a long build at each pin bump; between
  bumps the published packages stand.
- On the machines of decision 4: the Limine config, the slots and doctor's
  `kernel` check handle a second kernel. Today they know one:
  `limine::KernelFiles` has one constructor, `arch_linux`
  (`vmlinuz-linux`, `initramfs-linux.img`), and `limine::standard` writes
  one kernel's entries. The coverage data (ADR 0044) is the stock
  `linux`'s; a hardware kernel's own drivers are not held to it.
- NVIDIA's prebuilt drivers are for the stock `linux` only (`nvidia-open`
  from Arch, `nvidia-580xx` from `[simurvan-nonfree]`, depending on exactly
  `linux=VERSION`). A Surface Book with an NVIDIA GPU, running
  linux-surface, gets the DKMS variants instead (decision 4), with a
  compiler and the headers on that machine.
- The ESP holds two kernels' files and the slots: about one more kernel
  and initramfs on those machines, inside the 1 GiB of ADR 0021.
- Tests: the `acpi` condition and each new row on recorded machines; the
  `wl` id list against the package's aliases and the kernel's data; the
  held-back kernel when a module does not build; the kernels' pins and
  source hashes; the trial and fallback with two kernels (unit tests in
  `limine.rs`); fwupd's settings held by a test; the harness on every
  such pull request, from the first.

## Decided questions

The first draft left these to Saman. Each answer is folded into the
decision named.

1. **Where `linux-t2` and `linux-surface` come from.** Simurvan builds
   each in CI from a pinned upstream commit of its patch set, sources
   checked by hash, into `[simurvan]` and its Codeberg mirror, signed with
   the repository key; a new patch-set version moves only by a reviewed
   pin bump pull request (decision 4). Mirroring upstream's binaries was
   not taken: t2linux's `arch-mact2` packages carry no signature to check
   (its own guide sets `SigLevel = Never`). Machines reading upstream
   directly was not taken: it leaves the snapshot's pinning (ADR 0012).
   Decided 2026-12-07 17:41, Saman.
2. **Which Surfaces get the kernel.** Every Surface, by DMI or ACPI
   `MSHW0084` (decision 4). Decided 2026-12-07 17:41, Saman.
3. **Where `broadcom-wl-dkms` comes from.** Arch's `extra` on the
   snapshot, not a mirror in `[simurvan-nonfree]` (decision 3). This
   withdraws the nonfree extension of 15:05 and the amendment of ADR 0043
   decision 1 the first draft carried: `[simurvan-nonfree]` is
   `testing` only, so a mirrored `wl` would bar the machine from `stable`,
   and `extra` already carries the unmodified package with its license.
   Decided 2026-12-07 17:41, Saman.
4. **A kernel update whose `wl` module does not build.** Held back, as
   ADR 0043 decision 6 holds it for NVIDIA (decision 3). Decided
   2026-12-07 17:41, Saman.
5. **The installer on a T2 Mac.** `linux-t2` as a second live boot entry
   only if the measured ISO stays inside ADR 0045's margin; otherwise an
   external USB keyboard, said by the notice and the docs (decision 4).
   Decided 2026-12-07 17:41, Saman.
6. **NVIDIA on a machine with a hardware kernel.** The DKMS variants,
   built for every installed kernel and signed once the key exists; a
   failed build holds the kernel back (decision 4). Decided 2026-12-07
   17:41, Saman.
7. **The order of decision 8.** The harness first, then `wl`, then the
   kernels, then fwupd (decision 8). Decided 2026-12-07 17:41, Saman.

## Rollback

Each pull request reverts on its own. A machine that got `wl`, a hardware
kernel or fwupd keeps the packages (they become ordinary installed
packages); the stock kernel was never removed, so a reverted hardware-kernel
change leaves a machine that boots the stock kernel from its own entry.
`simurvan rollback` undoes any of them on one machine, since each came
through an install or update's snapshot pair (ADR 0006). The `acpi`
condition is additive: a table without `acpi` rows reads as before.
