# 0044. The hardware table is held to the kernel; current hardware gets its rows

- Status: proposed (2026-12-04; Saman: «سخت افزار های نسل جدید و امروزی رو هم باید ساپورت کنیم»)
- Date: 2026-12-04
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (the hardware table and its matcher; this is its step H2e), [0012](0012-dated-arch-snapshots.md) (the dated snapshot and its weekly move), [0036](0036-client-software-rendering-and-draw-watchdogs.md) (software drawing)

## Context

ADR 0042's table was written by hand from the vendors' lists. Two things
it could not promise:

- **That nothing falls through.** A row recognises the ids someone typed.
  A GPU, Wi-Fi card or NPU the snapshot's kernel drives but no row knows
  gets nothing, and nobody is told. Reading the 7.3 kernel showed this was
  already happening: Intel's GMA 500/600/3600 (PowerVR, vendor id 8086,
  driven by `gma500_gfx`) was taken by the newest Intel row and given
  Intel's media and Vulkan drivers, which do not know it.
- **That the firmware is there.** Arch splits `linux-firmware` into parts
  (`linux-firmware-intel`, `-amdgpu`, `-mediatek`, ...), and the meta
  package the base set installs depends on twelve of them, not all
  (snapshot 2026/11/29: `linux-firmware-marvell`, `-qcom`, `-mellanox`,
  `-nfp`, `-liquidio`, `-qlogic` are optional). A driver whose firmware is
  in a part the base set lacks loads nothing. Reading the kernel showed
  this too: Marvell's `mwifiex_pcie` (88W8897, the Surface Pro 4 to 7's
  Wi-Fi) loads `mrvl/pcie8897_uapsta.bin`, which only
  `linux-firmware-marvell` carries.

And machines of 2024 to 2026 need things the table did not say: Lunar
Lake, Battlemage and Panther Lake graphics are driven by `xe`, not
`i915`; Intel and AMD laptops have NPUs; their cameras sit behind Intel's
IPU6 and IPU7; Wi-Fi 7 cards are Intel BE200/BE201, MediaTek MT7925,
Qualcomm WCN7850 and Realtek RTL8922AE; laptops have sensor hubs and USB4.

The third-party distro (`install/config/hardware/`) was read for what such machines need
and how it goes wrong; nothing of it is taken. It installs for current
hardware by name patterns and DMI strings run once, and has no way to know
that a kernel it ships drives hardware its scripts never mention, or that
a firmware part is missing.

## Decision

1. **The kernel's own word, committed as data.**
   `packaging/hardware-coverage.sh` reads, from the Arch Linux Archive on
   the snapshot's day only:
   - the exact `linux` package of the day's `core`, checked against the
     SHA-256 its database gives, its modules indexed with `depmod` (Arch's
     package ships no `modules.alias`: pacman's hook makes it);
   - every PCI id (vendor, device, class where the alias gives one) of
     every module under the directories of
     `packaging/hardware-coverage/scope.conf`: all graphics
     (`drivers/gpu`, virtual machines' GPUs included), accelerators
     (`drivers/accel`), Wi-Fi (`drivers/net/wireless`), Bluetooth,
     Intel's camera units, the sensor hubs and Thunderbolt/USB4, and
     built-in drivers from the kernel image. A directory is read whole, so
     a driver the kernel adds there is read without anyone listing it;
   - the firmware every such module and every module it needs names
     (`modinfo`'s `firmware:`), and the package of the day's `core` or
     `extra` that carries each file (`core.files`, `extra.files`; `.zst`
     and `.xz` as pacman installs them; a directory pattern as a
     directory; for iwlwifi, the newest API at or below the one asked
     for, as the driver loads it);
   - `linux-firmware`'s own dependencies: the parts the base set installs;
   - the ids NVIDIA's README lists for the exact `nvidia-open` of the
     day's `extra` (the open modules' aliases match every NVIDIA display
     device, so the README is NVIDIA's list).

   The result, `packaging/hardware-coverage/linux.tsv`, is sorted and the
   same for the same day (80 drivers, 2,318 PCI ids on 2026/11/29, linux
   7.3.6.arch1-1, linux-firmware 20261124-1, nvidia-open 620.73.04-2).
   Firmware a module names that no package carries is listed as
   `fw-missing`, for people: some are real gaps (MediaTek's MT7935, not in
   linux-firmware yet), others are names a driver lists for steppings that
   never shipped (iwlwifi's `a0`).

2. **The weekly snapshot move makes it again.** `move-snapshot.yml` runs
   the script after `move-snapshot.sh` and commits the file with the move
   (and, fixing an omission of ADR 0042 H2b, `packaging/nvidia-580xx/PKGBUILD`,
   whose `_linux` the move writes). A unit test refuses the data when its
   snapshot is not `snapshot.conf`'s or its `linux` is not the one
   `nvidia-580xx` is built for, so a kernel cannot move without it.

3. **Every id is decided.** `packaging/hardware-coverage/coverage.toml`
   says, for every driver of the data, one of: the rows of the table that
   take its ids; `base` (the kernel and the base set are all it needs, and
   no row may take it); or `unsupported`, with the reason. Narrower
   exceptions name a vendor, ids or a class. The coverage test
   (`crates/simurvan-install-core/src/hardware_coverage.rs`) runs the
   table's own matcher on one simulated device per id (on x86_64, no
   battery, no CPU line, bound to the driver); an alias with no device id
   (`1002:*`, `*:*` by class) is tried at every boundary of the table's
   lists and ranges, which decides every id the same way. It fails when:
   - a driver has no decision, or a decision names nothing in the data;
   - an id is taken by no row, or by a row its decision does not allow,
     or a `base` driver's id is taken by any row (a virtual machine's GPU
     included: the ISO E2E's QEMU VGA is `bochs` 1234:1111);
   - a driver's firmware is in a part of linux-firmware neither the base
     set nor the row that takes the id installs.

   *Amended 2026-12-18:* firmware is checked per package, and linux.tsv
   records missing firmware per driver, so a chip whose own files are in
   no package still counted as covered: the Wi-Fi of Apple's T2 Macs
   (BCM4364, brcmfmac) was "kernel only". A decision now also says
   `missing_firmware` (the files the chip behind its ids loads that no
   package carries; only on an `unsupported` decision naming the chip's
   ids) and `said_by` (the row whose note tells a person on those machines,
   and the words it must say). For a driver that names its firmware by
   chip (brcmfmac's PCIe files), every missing file is owned by exactly one
   decision, and a file a package carries again makes its decision stale.

   So a new kernel's new hardware, a new driver, or firmware moving to an
   optional part stops the snapshot's pull request until a row or a
   reasoned decision is written. Rows written from the kernel's own lists
   (NPUs, cameras, sensor hubs, Marvell Wi-Fi) are held to equal them
   exactly, and the Gen8-to-Gen11 list to equal i915's ids less xe's.

4. **The rows for current hardware**, each with its sources:
   - *Intel graphics.* xe drives Gen12 (Tiger Lake) and newer; it binds
     Lunar Lake, Battlemage, Panther Lake and Nova Lake-S by default on
     7.3, and needs `force_probe` for the generations i915 still drives
     (Tiger Lake to Arrow Lake) and for Nova Lake-P and Crescent Island
     (`xe_pci.c`, v7.3; Arch sets `CONFIG_DRM_I915_FORCE_PROBE="*"` and
     `CONFIG_DRM_XE_FORCE_PROBE=""`). The table's userspace is the same for
     both drivers (Mesa's `vulkan-intel`, `intel-media-driver`), so the
     generations split by id, not by driver: Gen8 to Gen11 is a closed list
     (i915's ids less xe's, less the older rows), and every other Intel GPU
     is Gen12 or newer and also gets `vpl-gpu-rt` (Intel's VPL runtime,
     "Tiger Lake and newer"), for Quick Sync in programs using oneVPL.
     Intel's GMA 500/600/3600 get their own row, before the newest: a note
     that no 3D driver exists, nothing installed.
   - *NPUs.* Intel (`intel_vpu`: Meteor Lake to Panther Lake) and AMD
     (`amdxdna`: Phoenix to Strix and later) are driven by the kernel, with
     their firmware in `linux-firmware-intel` and `-amd`, both in the base
     set. Their user space is in Arch's extra (`intel-npu-driver`, which
     pulls OpenCV; `xrt` and `xrt-plugin-amdxdna`, which pull Boost and
     Protobuf) but nothing on Simurvan's desktop uses an NPU, so the rows
     are notes naming the exact `pacman -S`, not installs.
   - *Cameras.* IPU3 and IPU6 (Skylake to Arrow Lake): `libcamera` and
     `pipewire-libcamera`; libcamera's ipu3 pipeline, and for IPU6 its
     simple pipeline with the software ISP (libcamera v0.7.2 `simple.cpp`,
     both built for x86_64 by Arch's `auto` set). IPU7 (Lunar Lake,
     Panther Lake): the same packages, libcamera lists `intel-ipu7` too, but
     the kernel driver is in staging (`drivers/staging/media/ipu7/TODO`), so
     its note says it may not work at all. The IPU firmware is in
     `linux-firmware-intel`; these drivers name no firmware in `modinfo`,
     so this one is checked by hand, not by the test.
   - *Sensor hubs* (Intel ISH, AMD SFH): `iio-sensor-proxy`, which its own
     udev rule starts; the note says the desktop does not rotate or dim
     from it yet.
   - *Thunderbolt and USB4:* `bolt`, started by its own udev rule. The row
     matches whatever the kernel's `thunderbolt` driver bound, so USB4
     hosts of any maker are taken by class through the kernel. For this,
     a `pci` match may leave out `vendor` when it gives `drivers`.
   - *Wi-Fi 7 and Bluetooth*: nothing but the base set. Every Wi-Fi and
     Bluetooth driver's firmware is checked to be in the base set
     (BE200/BE201, MT7925, WCN7850's `ath12k`, RTL8922AE's `rtw89`
     included), except Marvell's: `marvell-wifi` installs
     `linux-firmware-marvell` for `mwifiex_pcie` and `mwl8k`.
   - *AMD Zen 5, Strix Point, Strix Halo, RDNA 4:* nothing new. `amdgpu`
     claims every AMD display device by class, its firmware is in
     `linux-firmware-amdgpu` (base set), VA-API is Mesa's, and `amd-pstate`
     runs in active (EPP) mode by default (Arch's 7.3.6.arch1-1 config:
     `CONFIG_X86_AMD_PSTATE_DEFAULT_MODE=3`) with `power-profiles-daemon`
     already in the base set. Recorded machines prove the plan.
   - *NVIDIA Blackwell* (RTX 50 desktop and laptop): every id of NVIDIA's
     620.73.04 README is 0x1e00 or above, so all of them, RTX 5090
     (0x2b85) and the 5070/5090 Laptop GPUs (0x2d58, 0x2c58) included,
     take `nvidia-turing-and-newer`; no new kernel argument. GB10 and N1X
     keep their own aarch64 row.

5. **Not done, and why.**
   - `intel-lpmd`: its own README says its configuration files "disable
     lpmd by default" and that dynamic CPU selection is off by default
     because it can confine programs to fewer CPUs. Turning it on is
     tuning Simurvan cannot verify without the hardware.
   - `fprintd`: readers are USB and libfprint knows them, but a reader is
     useful only with PAM wired into the login screen, `sudo` and the lock
     screen. That is its own change.
   - Snapdragon X laptops: aarch64's kernel is not Arch's `linux`, and
     their firmware needs `linux-firmware-qcom`; the coverage data is
     x86_64's.
   - Intel CPUs of family 18 and later (Nova Lake): the CPU rows match
     family 6 and miss them; to be decided with their first recording.

6. **Honest about what is proved.** The recorded machines of the tests
   (Lunar Lake, Panther Lake, Arrow Lake desktop and laptop with an RTX
   5070 Laptop GPU, Strix Point, Strix Halo, a Zen 5 desktop with an RX
   9070 XT) are written from real ids (pci.ids, the kernel's lists), not
   recorded on those machines. Nothing here ran on such hardware.
   `docs/HARDWARE.md` says, row by row, what is matched and what is
   verified, and nothing is called verified without a hardware report.

## Consequences

- A kernel move cannot bring hardware the table ignores: the pull request
  of the move fails until someone decides, in a reviewed file, with a
  reason.
- Firmware that moves between parts of linux-firmware, or a driver whose
  firmware is in a part the base set lacks, is caught before a release.
- Gen12 and newer Intel machines get `vpl-gpu-rt` (12 MB installed);
  machines with these devices get `libcamera`, `pipewire-libcamera`,
  `iio-sensor-proxy`, `bolt` or `linux-firmware-marvell`. Hybrid laptops'
  plans change only by these.
- `hardware-plan.json`'s format does not change (the plan's fields are the
  same); the table reads `pci` without `vendor` only with `drivers`.
- The data file is about 88 KB and changes with every kernel; it is
  generated, and its diff is the list of hardware a kernel added.
- The script downloads about 220 MB (the kernel, two files databases) per
  run, on the move workflow only. CI's own test of it builds a made-up
  kernel and needs no network.
- Rollback: reverting removes the rows and the test; no installed system
  depends on the data file.
