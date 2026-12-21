# Machines for the hardware report (ADR 0025 decision 3) and plan (ADR 0042)

Each file describes one machine as the report and the hardware plan read
it (`/sys`, `/proc/cpuinfo`, the kernel's log, the disks' own health), one
fact per line; the format is in `crates/simurvan-install-core/src/fake.rs`
(`machine`). The plan's tests are in `hardware_plan.rs`.

- `qemu-q35-ovmf.txt`: the end-to-end test's virtual machine (QEMU q35,
  OVMF without Secure Boot, standard VGA, virtio disk), as its live ISO
  saw it in CI.
- `laptop-intel-nvidia.txt`: an Intel Tiger Lake laptop with an NVIDIA
  RTX 3060 (hybrid graphics), Intel AX201 Wi-Fi whose firmware file is
  missing, Intel Bluetooth.
- `desktop-amd-secureboot.txt`: an AMD Rembrandt machine with Secure Boot
  on, a Realtek USB Bluetooth dongle without its firmware, and a SATA disk
  that reports it is failing.

For the hardware plan (ADR 0042), each with its CPU, DMI strings and
battery where the plan reads them:

- `laptop-intel-gen12.txt`: Tiger Lake laptop (Iris Xe, Gen12).
- `laptop-intel-haswell.txt`: Haswell laptop (HD 4400, Gen7.5): the older
  VA-API driver.
- `laptop-amd-apu.txt`: AMD Phoenix laptop (Radeon 780M).
- `laptop-intel-nvidia-turing.txt`: Coffee Lake laptop with a GTX 1650
  Mobile (Turing): hybrid graphics.
- `laptop-intel-nvidia-pascal.txt`: Kaby Lake laptop with a GTX 1050
  Mobile (Pascal, a 3D controller): hybrid graphics on NVIDIA's 580 driver.
- `laptop-amd-nvidia-ampere.txt`: Rembrandt laptop (Radeon 680M) with an
  RTX 3060 Laptop GPU (Ampere): hybrid graphics, the AMD GPU primary.
- `laptop-amd-nvidia-pascal.txt`: Raven Ridge laptop (Vega 8) with a
  GeForce MX150 (Pascal, a 3D controller): hybrid graphics on NVIDIA's 580
  driver, the AMD GPU primary.
- `desktop-nvidia-pascal.txt`: Ryzen desktop with a GTX 1080 (Pascal).
- `desktop-nvidia-kepler.txt`: Haswell desktop with a GTX 770 (Kepler).
- `desktop-nvidia-blackwell.txt`: Ryzen 7000 desktop with an RTX 5090
  (Blackwell) driving the screen.
- `qemu-virtio-gpu.txt`: QEMU with virtio-vga and a CPU that says
  `hypervisor`.
- `surface-laptop-3.txt`: Microsoft Surface Laptop 3 (Ice Lake).
- `vmware-workstation.txt`: VMware Workstation with its SVGA GPU (vmwgfx)
  and VMware's DMI strings: the guest tools' row (ADR 0253).
- `framework-13-intel.txt`: Framework Laptop 13 (Meteor Lake).
- `laptop-intel-broadcom-wl.txt`: Haswell laptop with Broadcom's BCM43142
  Wi-Fi (`14e4:4365` on Dell's board `1028:0016`), which only Broadcom's
  `wl` drives (ADR 0068): a described machine, not a recording.

Current generation (ADR 0044):

- `laptop-intel-lunar-lake.txt`: Lunar Lake (Arc 140V on xe, NPU, IPU7
  camera, sensor hub, CNVi Wi-Fi 7 and Bluetooth on PCIe, Thunderbolt).
- `laptop-intel-panther-lake.txt`: Panther Lake, the same parts.
- `desktop-intel-arrow-lake.txt`: Arrow Lake-S desktop (i915, NPU, BE200).
- `laptop-intel-arrow-lake-nvidia-blackwell.txt`: Arrow Lake-H with an RTX
  5070 Laptop GPU (Blackwell), IPU6 camera, NPU, Thunderbolt.
- `laptop-amd-strix-point.txt`: Strix Point (Radeon 890M, XDNA 2 NPU,
  Sensor Fusion Hub, MT7925 Wi-Fi 7, USB4).
- `laptop-amd-strix-halo.txt`: Strix Halo (Radeon 8060S, NPU).
- `desktop-amd-rdna4.txt`: Zen 5 desktop with an RX 9070 XT (RDNA 4) and
  WCN7850 Wi-Fi 7.

Brand hardware (ADR 0047):

- `laptop-intel-nova-lake.txt`: Nova Lake-P laptop, the first Intel client
  CPU of family 18 (model 3), its GPU on xe.

The device ids are real (pci.ids, usb.ids, the kernel's and NVIDIA's own
lists); every file but `qemu-q35-ovmf.txt` is written from those ids and
the kernel's own messages, not recorded on the machine it names. Their DMI
strings, CPU models and PCI slots are typical, not read from the machine.
A recording from a real machine replaces them: `/run/simurvan/hardware.txt`
and the ids under `/sys/bus/pci/devices` of the live ISO on that machine
are what a bug report sends.
