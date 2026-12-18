# 0042. The machine says what it needs

- Status: accepted (2026-12-04, Saman: «میخوام از خود سخت افزار تشخیص بده و نصب کنه … فراتر بریم»); report wording amended by [0058](0058-the-install-finishes-and-the-report-names-the-driver.md) (the hardware report names the NVIDIA driver the plan gives)
- Date: 2026-12-04
- Supersedes: the Intel/AMD-only scope of [0005](0005-hardware-scope.md), for graphics drivers (decision 3)

## Context

Saman installed Simurvan from an older ISO and the desktop was slow and
laggy. Whatever the exact cause on that machine (it was not recorded, and
nothing below claims to know it), the installer gives every machine the
same hardware packages and nothing else. `steps.rs`' `BASE` has
`linux-firmware`, `sof-firmware`, `intel-ucode` and `amd-ucode`; Mesa comes
in as a dependency of the desktop. So, on every machine:

- **No Vulkan driver.** Mesa's `vulkan-intel`, `vulkan-radeon` and
  `vulkan-nouveau` are separate packages in Arch. A program that draws with
  Vulkan finds no GPU.
- **No video decoding on Intel.** Mesa decodes video for AMD itself (Arch's
  `mesa` 1:26.3.1-3 provides `libva-mesa-driver`), but Intel's VA-API
  drivers are separate: `intel-media-driver` for Broadwell (Gen8) and newer,
  `libva-intel-driver` for the generations before. Without them every video
  is decoded by the CPU.
- **No NVIDIA driver.** ADR 0005 scoped Simurvan to Intel and AMD until
  the 1.0 beta, and the hardware report (ADR 0025) says "no supported
  NVIDIA driver yet". An NVIDIA GPU runs on nouveau.
- **Nothing for a maker's machine.** No tool or setting for a Framework, an
  ASUS ROG, a Surface or a Mac, even where Arch has one.

What a machine needs is a fact about its hardware, and the kernel already
says what the hardware is: PCI and USB ids, the driver it bound, DMI
strings, the CPU's vendor, family, model and flags, a battery. The hardware
report reads exactly these, from a root directory, so its tests run on
recorded machines (`tests/fixtures/hardware/`).

The third-party distro (its `install/config/hardware/`) handles the
same ground with shell scripts run once at install: each greps `lspci` or
DMI and, on a match, installs packages and writes files (`nvidia.sh`,
`vulkan.sh`, `intel/video-acceleration.sh`, `fix-surface-keyboard.sh`,
`apple/`, `asus/`, `framework/`, `lenovo/`). It tells NVIDIA generations
apart by marketing names (its NVIDIA GSP check: `RTX [2-5][0-9]{3}`,
`GTX 16`…) and Intel generations by words in `lspci` ("gma", "uhd
graphics"). We read those scripts for *what* hardware needs handling; none
of their code or structure is taken. Their limits are the ones Simurvan
does not want: a name pattern misses a GPU with an unexpected name; the
scripts run once, so a GPU added later, or a script that misfired, is never
seen again; nothing tests them; and what they did is not recorded anywhere
a later run can compare against.

## Decision

1. **A hardware table, as data.** What hardware needs is written once, in
   `system/usr/share/simurvan/config/hardware.toml`. simurvan-install-core
   embeds that file when it is built (`include_str!`), so the program and
   its table cannot disagree; the package installs the same file in
   `/usr/share/simurvan/config/` (sealed with the rest, ADR 0028) for
   people and bug reports. Each `[[row]]` has an `id`, a `reason`, the
   `source`s its facts come from, and one or more `[[row.when]]` blocks;
   it fires when any block matches, and a block matches when all its
   conditions do:
   - `pci` (vendor; base class; exact `devices`, `ranges`, the bound
     `drivers`), and `with_pci` for a second device (hybrid graphics);
   - `usb` (vendor, products);
   - `dmi` (`sys_vendor`, `product_name`, `product_family`,
     `product_version`, `board_vendor`, `board_name`; `*` patterns, case
     not counted);
   - `cpu` (`vendor`, `family`, `min_model`, `flags`, `without_flags`);
   - `battery`, and `arch` (`x86_64`, `aarch64`).

   A row gives `packages` (Arch's official repositories, on Simurvan's
   snapshot), `aur` (packages not in Arch's repositories, which Simurvan
   builds into `[simurvan]` before any machine gets them: decision 3),
   `cmdline` (kernel arguments), `modprobe` (lines for `/etc/modprobe.d`),
   `services`, and a `note` for what no package fixes. Rows with a `group`
   are a classifier: each PCI device goes to the first row of its group
   that matches it, so the old Intel generations are closed lists and the
   last row of the group takes every newer GPU. In a group named in
   `exclusive` (`nvidia-driver`) only one row fires on a machine.

   The table is checked before it is used (`Table::problems`, refused by
   `Table::parse`, asserted empty in the tests): unique ids, a reason and
   a source on every row, a row that gives something, package and unit
   names, `options`/`blacklist` lines only, ranges the right way round, no
   id listed twice, no package both official and to be built, and no
   kernel argument given two values by two rows anywhere in the table
   (so no machine can ever get both).

2. **A pure matcher.** `simurvan_install_core::hardware_plan` reads a root
   directory the way the hardware report does (`/sys/bus/pci`,
   `/sys/bus/usb`, `/sys/class/dmi/id`, `/sys/class/power_supply`,
   `/proc/cpuinfo`, and each PCI device's `boot_vga`) and returns a
   `Plan`: packages, packages to build, kernel arguments, modprobe lines,
   services (each sorted, once each), the GPU the desktop runs on, the
   rows that fired in the table's order with what on the machine made
   each fire (`pci 0000:01:00.0 [10de:1f91]`, `dmi sys_vendor=Framework`,
   `cpu GenuineIntel family 6 model 140`, `battery`), and the notes. It
   changes nothing; the same machine gives the same plan, byte for byte.
   `simurvan hardware plan` prints it (`--json` too). The recorded-machine
   format of the report's tests is shared (`fake::machine`) and gains the
   lines the plan reads (`dmi`, `cpu`, `battery`, `bootvga`).

3. **NVIDIA by its device id, from NVIDIA's own lists.** This supersedes
   ADR 0005's Intel/AMD-only scope: NVIDIA GPUs are now hardware Simurvan
   chooses a driver for. A GPU's generation is read from its PCI device
   id, never from its name:
   - **Turing and newer: `nvidia-open` and `nvidia-utils`,** with
     `nvidia_drm.modeset=1 nvidia_drm.fbdev=1`. These GPUs have the GSP
     processor NVIDIA's open kernel modules need. The open modules'
     README (620.85.02) lists 843 device ids, 0x1e02 (TITAN RTX) to 0x31c3
     (GB300), and every NVIDIA GPU before Turing has an id below 0x1e00, so
     the row takes `[0x1e00, 0xffff]`: Ampere, Ada, Blackwell (RTX 5090 is
     0x2b85) and GB10 (0x2e12) included, and an id newer than this table
     too, which is the newest-safe choice. Arch builds `nvidia-open` for
     its `linux` (620.73.04-2 on the 2026/11/29 snapshot); no `lib32-`
     packages. The two kernel arguments are already Arch's and NVIDIA's
     defaults; they are written out so the boot does not depend on a
     packager's patch.
   - **Maxwell, Pascal and Volta: NVIDIA's 580 legacy branch.** NVIDIA's
     590 driver dropped them and Arch replaced `nvidia` with `nvidia-open`
     (which `replaces nvidia<=580.119.02-2`). The row lists exactly the
     160 ids NVIDIA's 580.196.07 README (Appendix A, "Current NVIDIA GPUs")
     gives below 0x1e00, 0x1340 to 0x1df6; that list is closed. The
     driver is **not in Arch's repositories**: the AUR has
     `nvidia-580xx-dkms` and `nvidia-580xx-utils` (580.196.07-1 on
     2026-12-04), so the row names them under `aur`, with `linux-headers`
     for DKMS. H2 builds them, or a module package for Simurvan's kernel,
     into `[simurvan]`; until then the plan says so in its note and the
     GPU stays on nouveau.
   - **Anything else below 0x1e00, Kepler and older: nouveau** (the
     kernel's driver, with Mesa's OpenGL), and nothing to install. When it
     cannot draw, ADR 0036's software drawing and watchdogs take over,
     over ADR 0040's night. An NVIDIA id that is not on either list is
     never guessed at: below Turing's first id it is nouveau.
   - **Hybrid laptops keep the integrated GPU primary.** With a battery and
     an Intel or AMD GPU beside the NVIDIA one, the plan's primary GPU is
     the Intel or AMD one, and a Turing-or-newer NVIDIA GPU adds
     `nvidia-prime` (`prime-run` starts a program on it). Elsewhere the
     primary GPU is the firmware's boot display (`boot_vga`), else the
     first GPU: a desktop's screen is where the firmware showed its own.
     *Amended 2026-12-18:* the 580 row ([0043](0043-simurvan-nonfree.md))
     came after this decision and the hybrid row was not widened with it,
     so a Maxwell, Pascal or Volta laptop GPU got the 580 driver and no
     `prime-run`. The hybrid row now also takes the 580 row's exact ids (a
     test holds the two lists equal), and its `nvidia-prime` waits with
     the NVIDIA driver of the same GPU: installed alone, it would bring
     Arch's `nvidia-utils`, which `nvidia-580xx-utils` conflicts with. A
     GPU left on nouveau still gets no `nvidia-prime`.
   - **One NVIDIA driver per machine.** Two NVIDIA GPUs of different
     generations get the first row's driver; the plan names the GPU left
     without one, instead of installing two drivers that conflict.
   - **N1X (RTX Spark) and GB10 on aarch64: a placeholder row.** Scope as
     the third-party distro's: ASUS ProArt P14 and P16, Dell XPS 16. The row matches the
     GPU's ids (0x2e03, 0x2e06, 0x2e13, and GB10's 0x2e12) on aarch64 and
     says, as a note, that its kernel comes in a later change; it installs
     nothing. It matches by GPU id, not by DMI, because those machines'
     DMI strings are not recorded yet.

   Whether a machine with an NVIDIA GPU ends up with a working desktop is
   **not tested on real hardware** by this decision. Secure Boot must be
   off to install at all (ADR 0025), so the unsigned modules load.

4. **Intel, AMD and virtual machines.**
   - Intel: the kernel's own lists (`include/drm/intel/pciids.h`) give
     the generations. G45 to Sandy Bridge: `libva-intel-driver`. Gen7
     (Ivy Bridge, Bay Trail, Haswell): `libva-intel-driver` and
     `vulkan-intel` (Mesa's hasvk). Older than G45: nothing (Mesa's OpenGL
     only; a note). Every other Intel GPU is Gen8 or newer:
     `intel-media-driver` and `vulkan-intel`.
   - AMD: `vulkan-radeon`; VA-API is in `mesa`. A GPU the kernel drove
     with `radeon` gets nothing (RADV needs `amdgpu`) and a note.
   - CPU microcode: `intel-ucode` or `amd-ucode` for the CPU the machine
     has, never in a virtual machine (the `hypervisor` flag). `BASE`
     still installs both; H2 decides whether it stops.
   - Intel laptops (a battery, family 6 from model 42, Sandy Bridge, up):
     `thermald`, enabled, so the CPU follows the firmware's thermal
     tables.
   - Virtual machines get no GPU package: their GPUs (virtio, QEMU's
     standard VGA, VMware, VirtualBox) are matched by no row, and the CPU
     rows skip a `hypervisor` CPU. A GPU passed through to a VM is real
     hardware and gets its row.

5. **Makers' machines: only what can be justified.** A row is in the table
   when an official Arch package or a kernel or module option we are sure
   of answers it, or when it only says what does not work (a note):
   - Framework (`sys_vendor` Framework): `framework-system`
     (`framework_tool`: charge limit, firmware versions, expansion cards).
   - ASUS ROG and TUF (`product_family`), or the N-KEY keyboard
     (`0b05:1866`, `0b05:19b6`) asusctl names: `asusctl`. Contrary to
     what we expected, it is in Arch's extra (6.5.0-1 on the snapshot);
     its own udev rule starts `asusd`, so nothing is enabled.
   - Microsoft Surface: a note. Touch and pen need `iptsd` and the
     linux-surface kernel, neither in Arch's repositories. The keyboard's
     modules are read from sysfs like any keyboard's (ADR 0033); that
     this covers every Surface keyboard is not verified.
   - Apple T2 Macs (`106b:1801`, `106b:1802`): a note. Keyboard, trackpad
     and sound go through the T2, which needs the t2linux kernel.

   Not in the table, and left for H4 (each needs a package Simurvan would
   build, or a setting we cannot yet vouch for): Surface touch (`iptsd`);
   Apple T2 (`linux-t2`, `apple-bcm-firmware`, `t2fanrd`, `tiny-dfr`) and
   the SPI keyboards of 2015 to 2017 MacBooks (`macbook12-spi-driver`);
   Lenovo Yoga Pro 7 bass speakers (an HDA pin model through
   `snd-sof-intel-hda-generic`'s `hda_model`, not verified); the speaker,
   microphone and touchpad fixes of particular ASUS, Dell and HP models;
   Framework 13 AMD's microphone profile and Framework 16's keyboard
   lighting rule; Broadcom BCM4360/4331 Wi-Fi; `intel-lpmd` for hybrid
   Intel CPUs; Intel IPU6/7 cameras; `iio-sensor-proxy` and rotation for
   2-in-1s; `libva-nvidia-driver` and its environment for NVIDIA-only
   desktops; NVIDIA's suspend services and early KMS in the initramfs.

6. **Beyond the third-party distro.** The same ground, handled differently:
   - *Data, not scripts.* A machine is a row, read and checked, not a
     script that runs; the program cannot drift from the table.
   - *Ids from the vendors' own lists, not names.* NVIDIA's README lists
     and the kernel's Intel lists decide a GPU's generation; the old
     generations are closed lists and every newer GPU falls to the newest
     driver.
   - *Tested against machines.* Every row the tests name is matched
     against a recorded `/sys` and `/proc`, and the plan is asserted
     exactly, which rows fired and why included.
   - *Re-evaluated at every boot* (H3): the plan is not a one-shot; a GPU
     added or swapped is seen at the next boot.
   - *Offline* (H2): what the table can install is on the ISO, so a
     machine without a network gets its drivers too.
   - *Outcome verified* (H3): after a change, the boot checks that the
     driver the plan chose is the one bound, and says so when it is not.
   - *Every change in a snapper snapshot* (ADR 0006): installing a plan is
     a system change like an update, undone by `simurvan rollback`.

7. **In steps.** This decision is carried by four pull requests:
   - **H1** (this one): the table, the matcher, the tests on recorded
     machines, `simurvan hardware plan`. Nothing is installed yet.
   - **H2**: an install step that applies the plan inside the install's
     snapshot, and the ISO's offline cache of every package the table
     names; the `aur` packages built into `[simurvan]`.
   - **H3**: the plan read again at every boot, the outcome checked (the
     bound driver, the services), a change applied only through
     `simurvan update`'s snapshot pair.
   - **H4**: more makers' rows, from the list in decision 5, each with a
     recorded machine.

## Consequences

- The hardware a machine has decides what it gets, and every decision is
  one line of data with its reason and its sources, visible on the
  machine (`/usr/share/simurvan/config/hardware.toml`) and in
  `simurvan hardware plan`.
- ADR 0005's scope ends for graphics: NVIDIA becomes supported hardware in
  the plan. Until H2 installs the plan, the hardware report still says the
  installer does not install NVIDIA's driver (now pointing here).
- The table is only as right as its sources. The NVIDIA ranges are from
  NVIDIA's 620.85.02 and 580.196.07 lists and the Intel lists from Linux
  master, all read on 2026-12-04; a newer NVIDIA driver that drops Turing
  would need a new row. The recorded machines of the tests are written
  from real ids, not recorded on those machines: nothing here was run on
  real hardware.
- The 580 legacy driver is not in Arch's repositories; until Simurvan
  builds it, Maxwell, Pascal and Volta GPUs stay on nouveau, and the plan
  says so.
- H2 must keep ADR 0035's fallback image small: once `nvidia` is bound,
  `simurvan machine gpu-modules` names its modules, and the fallback
  initramfs carries them.
- Rollback: H1 changes no machine; reverting it removes a command and a
  file. From H2 on, an applied plan is inside a snapper pair (ADR 0006),
  undone by `simurvan rollback`.
