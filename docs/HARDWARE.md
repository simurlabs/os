# Hardware: what Simurvan does for it, and what is verified

What a machine gets is decided by the hardware table
(`system/usr/share/simurvan/config/hardware.toml`, ADR 0042), from the ids
the kernel reads; `simurvan hardware plan` shows it for the machine you are
on. The table is held to the snapshot's kernel (ADR 0044): every PCI id its
graphics, NPU, Wi-Fi, Bluetooth, camera, sensor hub and Thunderbolt drivers
bind is taken by a row or by a reasoned decision
(`packaging/hardware-coverage/coverage.toml`), and the firmware those
drivers load is installed.

Three words, and nothing stronger is claimed anywhere:

- **matched**: the table recognises the hardware by its id and installs
  what its row says; tested on a recorded machine
  (`tests/fixtures/hardware/`) written from real ids, not on the machine.
- **kernel only**: the snapshot's kernel drives it and its firmware is in
  the base set; nothing else is installed, and the coverage test checks
  that the firmware is there.
- **verified**: someone installed Simurvan on that hardware and its
  hardware report (`/var/log/simurvan/hardware.txt`) and plan
  (`/var/lib/simurvan/hardware-plan.json`) were read. **Nothing in this
  table is verified yet**, apart from QEMU virtual machines (the ISO E2E).

Snapshot 2026/11/29: linux 7.3.6.arch1-1, linux-firmware 20261124-1,
nvidia-open 620.73.04.

| Hardware | What Simurvan does | Status |
|---|---|---|
| QEMU/KVM virtual machine (virtio-gpu, standard VGA, QXL) | no GPU row; software drawing where needed (ADR 0036) | verified (ISO E2E) |
| VMware virtual machine (vmwgfx) | no GPU row; `open-vm-tools` with `vmtoolsd.service`, so the screen comes up at the host's size (ADR 0253) | matched |
| Intel Gen12+ graphics: Tiger Lake to Meteor Lake, Arrow Lake (i915); Lunar Lake, Battlemage, Panther Lake (xe) | `vulkan-intel`, `intel-media-driver`, `vpl-gpu-rt` | matched |
| Intel Gen8 to Gen11 graphics (Broadwell to Ice Lake, Jasper Lake) | `vulkan-intel`, `intel-media-driver` | matched |
| Intel Gen7 and older graphics | `libva-intel-driver` (and `vulkan-intel` on Gen7) | matched |
| Intel GMA 500/600/3600 (PowerVR) | a note: no 3D driver exists | matched |
| AMD graphics on amdgpu, RDNA 4 (RX 9070), Strix Point (890M) and Strix Halo (8060S) included | `vulkan-radeon`; VA-API is Mesa's | matched |
| AMD graphics left to radeon | a note: no Vulkan | matched |
| NVIDIA Turing and newer, Blackwell (RTX 50 desktop and laptop) included | `nvidia-open`, `nvidia-utils`, modesetting, VA-API through `libva-nvidia-driver` (ADR 0047); `nvidia-prime` on hybrid laptops; no suspend services (the open modules keep video memory across suspend themselves) | matched |
| NVIDIA Maxwell, Pascal, Volta | NVIDIA's 580 driver from `[simurvan-nonfree]` (ADR 0043), its suspend, hibernate and resume services, VA-API through `libva-nvidia-driver` (ADR 0047); `nvidia-prime` on hybrid laptops, with the driver | matched |
| NVIDIA Kepler and older | nouveau, a note | matched |
| Intel NPU (Meteor Lake to Panther Lake) | kernel and firmware; a note naming `intel-npu-driver` | kernel only |
| AMD NPU (XDNA: Phoenix to Strix) | kernel and firmware; a note naming `xrt-plugin-amdxdna` | kernel only |
| Intel IPU3/IPU6 cameras (Skylake to Arrow Lake) | `libcamera`, `pipewire-libcamera` (software ISP on IPU6) | matched; picture quality below the vendor's own driver |
| Intel IPU7 cameras (Lunar Lake, Panther Lake) | `libcamera`, `pipewire-libcamera`; the kernel driver is in staging | matched; may not work |
| Intel ISH, AMD SFH sensor hubs | `iio-sensor-proxy`; the desktop does not rotate or dim from it yet | matched |
| Thunderbolt 3 to 5, USB4 (any maker) | `bolt` (`boltctl`) | matched |
| Wi-Fi 7: Intel BE200/BE201, MediaTek MT7925, Qualcomm WCN7850, Realtek RTL8922AE; every other Wi-Fi driver of the kernel, except the Broadcom chips below whose firmware no package carries | firmware in the base set | kernel only |
| Marvell Wi-Fi (88W8897 in the Surface Pro 4 to 7, 88W8997, mwl8k cards) | `linux-firmware-marvell` | matched |
| Broadcom Wi-Fi that only Broadcom's `wl` drives: BCM4360, BCM4352, BCM4331, BCM4311, BCM43142 (`14e4:4365` on any board but Broadcom's own) and the rest of `wl`'s table less what the kernel drives (75 ids, ADR 0068) | `broadcom-wl-dkms` (Arch's, unmodified, with its license) with `dkms` and `linux-headers`: `wl` is built on the machine for every installed kernel. Not on the ISO: at the first boot with a network (a cable, or a phone's internet over USB), retried until it is in. A build that fails is said by doctor and the notice; a kernel whose `wl` does not build is held back alone, the rest of the update goes in (ADR 0073). Arch's package turns off the kernel's own Broadcom Wi-Fi drivers while it is installed. Secure Boot must be off (unsigned module) | matched |
| Broadcom Wi-Fi the kernel drives: `brcmfmac` (BCM4350, BCM4356, BCM4366 and the rest of its ids), `brcmsmac` behind `bcma` (BCM4313, BCM43224, BCM43225) | firmware in the base set; no `wl` | kernel only |
| Broadcom Wi-Fi `brcmfmac` drives but whose firmware no package carries (ADR 0044): BCM4355, BCM4364 and BCM4377 (Apple's T2 Macs), BCM4378 and BCM4387 (Apple's later Macs), BCM4359, BCM4365, BCM43752 | nothing: the card is found but cannot connect; on a T2 Mac doctor says so and offers a USB Ethernet adapter or a phone's internet over USB | not supported |
| Broadcom Wi-Fi only `b43`/`b43legacy` would drive and `wl` does not list (BCM4301, BCM4306, BCM4322, BCM43222, BCM43227, BCM43228) | nothing: `b43`'s firmware is in no package | not supported |
| Bluetooth (Intel on PCIe and USB, MediaTek, Realtek) | firmware in the base set, `bluez` | kernel only |
| AMD Zen 5 CPUs | `amd-ucode`; `amd-pstate` (EPP) is the kernel's default, `power-profiles-daemon` is in the base set | matched |
| Intel CPUs (family 6, and family 18: Nova Lake, Razor Lake) | `intel-ucode`; `thermald` on laptops (ADR 0047) | matched |
| Framework, ASUS ROG/TUF | `framework-system`, `asusctl` | matched |
| Dell laptops | `libsmbios` (`smbios-battery-ctl`, `smbios-thermal-ctl`) (ADR 0047) | matched |
| Lenovo, HP and other makers' laptops | the kernel's platform drivers (`thinkpad_acpi`, `ideapad-laptop`, `hp-wmi`, ...): charge limits where the firmware has them, power profiles through `power-profiles-daemon` (following the charger and the battery on its own, ADR 0261); Arch has no maker's tool for them | kernel only |
| Microsoft Surface touch and pen, Apple T2 Macs | a note: not supported yet (both need a kernel Simurvan does not build, ADR 0047); `simurvan doctor` warns with the note and what works instead (ADR 0068) | matched; held by the hardware harness |
| Fingerprint readers | not handled yet (needs PAM in the login screen, `sudo` and the lock screen) | not supported |
| Intel low-power mode daemon (`intel-lpmd`) | not installed: off by default in its own configuration | not supported |
| Snapdragon X laptops | aarch64 kernel; not covered by the coverage data | not supported |
| Data-centre accelerators (Instinct, Gaudi, Cloud AI 100, Crescent Island) | nothing | not supported |

## The hardware harness: the picks proved on a VM that claims the machine (ADR 0068)

Each pull request that the ISO E2E runs on also runs the hardware harness
(`tests/e2e/hardware-x86_64.sh`, one CI job per machine): a QEMU VM given
one real machine's identity, from the machine's file in
`tests/e2e/hardware/machines/`, installed from the pull request's ISO and
booted once from its disk. Every claimed value comes from a named real
machine (the file's `sources`):

- **DMI**: the system and board strings, by QEMU's `-smbios` types 1 and 2;
- **the CPU**: vendor, family, model, stepping and name (CPUID), and no
  hypervisor flag;
- **PCI functions**: the vendor, device, class and subsystem ids, served
  over vfio-user by the harness's own `fakepci.py`, with nothing behind
  them (no memory, no interrupt);
- **ACPI hardware ids** and **a battery**, by an extra ACPI table.

It asserts what Simurvan decided, on the live ISO and on the installed
system: the rows of `hardware-plan.json` with their `because` lines, the
packages installed or left for the first boot with a network, the rows'
services, the boot's own check finding nothing new, `simurvan doctor`'s
hardware check word for word, and the desktop's notice word for word
(`hardware-notice` run once, its notifications written down instead of
shown). The same files are held to the table, to doctor and to the notice
by `cargo test` (`crates/simurvan-doctor/tests/hardware_harness.rs`)
before any VM runs.

What it never proves: that a driver drives the device. No device is behind
a claimed id, and under KVM the CPU's identity is claimed, not its
silicon. A machine the harness passes stays **matched**; only a hardware
report from the real machine makes it **verified**.

| Machine (file) | What it holds |
|---|---|
| QEMU q35, nothing claimed (`qemu-q35`) | the control: no row fires, doctor says the base set is all it needs |
| Apple MacBook Pro 16-inch 2019 (`apple-macbookpro16-1`) | `intel-microcode`, `intel-thermald`, `apple-t2` by its T2's two PCI functions; doctor warns that the internal keyboard, trackpad and sound do not work and that its Wi-Fi and Bluetooth have no firmware, and what works instead (a USB Ethernet adapter, or a phone's internet over USB) |
| Microsoft Surface Pro 6 (`microsoft-surface-pro-6`) | `intel-microcode`, `intel-thermald`, `marvell-wifi` left for the first boot with a network (the VM's installed system has none), `microsoft-surface` by DMI; its ACPI `MSHW0084` claimed; doctor warns that the firmware waits for a network, and the notice asks for a cable or a phone over USB |
| Broadcom BCM4360 on Apple's board (`broadcom-bcm4360-apple`), the card alone | `broadcom-wl` by `14e4:43a0`: `broadcom-wl-dkms`, `dkms`, `linux-headers` queued for the first boot with a network, not installed; doctor and the notice say the Broadcom card's Wi-Fi driver waits and ask for a cable or a phone over USB |
| Broadcom BCM43142, Dell Wireless 1704 (`broadcom-bcm43142-dell-1704`), the card alone | the same, by `14e4:4365` on subsystem `1028:0016` |
| Broadcom BCM4366 on Broadcom's own board (`broadcom-bcm4366-own-board`), the card alone | no row: `14e4:4365` on subsystem `14e4:4365` is `brcmfmac`'s; nothing waits, the notice says nothing |
| Broadcom BCM4313 on Dell's board (`broadcom-bcm4313-dell`), the card alone | no row: `14e4:4727` is `brcmsmac`'s behind `bcma` |
| Broadcom BCM4350, Dell Wireless 1820 (`broadcom-bcm4350-dell-1820`), the card alone | no row: `14e4:43a3` is `brcmfmac`'s |

For the Broadcom machines the VM proves the claim reaching the guest (its
subsystem too), the pick, the queue, the later run waiting without a
network, and doctor's and the notice's words. It does not prove that DKMS
builds `wl`, that `wl`, `bcma`, `brcmsmac` or `brcmfmac` drives a card, or
anything about Secure Boot (the VM's firmware has it off, as every
Simurvan install needs until the machine-local key exists, ADR 0053): that
takes the real card.

A new machine is a new file: `python3 tests/e2e/hardware/machine.py check
FILE` says what is wrong with it, `cargo test -p simurvan-doctor --test
hardware_harness` holds its expectations to the code, and CI's matrix
picks it up (`machine.py list`).

## NVIDIA, generation by generation (ADR 0042, 0043, 0045, 0053)

The generation is read from the GPU's PCI device id (vendor `10de`) in the
table's `nvidia-driver` rows, never from its name; `machine.txt` names the
row each NVIDIA GPU takes and the driver bound now, and `simurvan doctor`
says when an installed driver cannot drive that generation.

| Generation (device ids) | Driver | How it reaches the machine | Secure Boot | Status |
|---|---|---|---|---|
| Turing and newer: RTX 20 to 50, GTX 16, Ampere, Ada, Blackwell, GB10 on x86_64 (`0x1e00` and up) | `nvidia-open`, `nvidia-utils` (Arch), `nvidia_drm.modeset=1 fbdev=1`, VA-API through `libva-nvidia-driver`; `nvidia-prime` on hybrid laptops | not on the ISO: at the first boot with a network, retried until it is in, one notification says what waits | must be off (unsigned modules); a machine-local key that signs them is decided, not built | matched |
| Maxwell, Pascal, Volta (the 160 ids of NVIDIA's 580.196.07 list, `0x1340`–`0x1df6`) | NVIDIA's 580 legacy driver (`nvidia-580xx`, `nvidia-580xx-utils`, unmodified, with NVIDIA's license) from `[simurvan-nonfree]`; suspend, hibernate and resume services; VA-API; `nvidia-prime` on hybrid laptops | as above, `nvidia-prime` with the driver; nouveau until it is in | must be off, as above | matched |
| Kepler and older, and any id on neither of NVIDIA's lists | nouveau (the kernel's), Mesa; nothing installed | in the kernel | no extra module | matched |
| N1X (RTX Spark) and GB10 on aarch64 (`0x2e03`, `0x2e06`, `0x2e12`, `0x2e13`) | none yet: a placeholder row, the desktop draws in software | later | — | matched (recognised only) |

No NVIDIA machine is **verified**: no hardware report from one has been
read. Not proven anywhere yet: NVIDIA's driver installing and binding on
real hardware at the first boot, suspend and resume, video decoding,
hybrid laptops' `prime-run`.

A machine that is not right: `/run/simurvan/hardware.txt` on the live ISO
and the ids under `/sys/bus/pci/devices` are what a bug report sends; a
recording replaces the written-from-ids fixture and turns *matched* into
*verified*.
