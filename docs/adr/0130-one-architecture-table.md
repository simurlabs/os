# 0130. One architecture table names every value that differs between x86_64 and aarch64

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fixes IC-6, SY-7, RC-2, UI-17 and the aarch64 part of SY-24 (medium/info). Builds on [0016](0016-aarch64-packages.md), [0017](0017-aarch64-lock-and-publication.md), [0018](0018-simurvan-on-aarch64.md) (aarch64 packages and `[simurvan]` on aarch64) and [0021](0021-limine-bootloader.md) (Limine). Does not change 0016 decision 9: the ISO and the installer stay x86_64 only.

## Context

The `simurvan` package is built for `x86_64` and `aarch64`
(`packaging/simurvan/PKGBUILD`), so `simurvan update`, rollback, the
Limine hook and `simurvan doctor` run on aarch64 machines today, and the
installer already carries the architecture through its hardware table.
But the values that depend on the architecture were spelled out as x86_64
constants wherever they were needed: `BOOTX64.EFI` in the install, the
Limine binary update, the move from systemd-boot and doctor; the root
partition type `8304` (Linux x86-64 root); `intel-ucode` and `amd-ucode`
in every install; `arch/x86_64` on the medium; the x86 boot protocol's
`HdrS` signature as the test of a kernel image and its setup header as
the source of a kernel's release; `shimx64.efi`, `grubx64.efi` and
`systemd-bootx64.efi` as other systems' loaders; the CPU's `hypervisor`
flag as the sign of a virtual machine; PCI display devices as the only
GPUs.

On aarch64 each of these is wrong in its own way: the Limine update fails
("BOOTX64.EFI is missing"), the libalpm hook never fires, every kernel
looks corrupt to the update's health check, kept module trees are never
pruned, other systems' loaders are not offered, a VM is not recognised and
an SoC GPU is "no graphics card".

## Decision

1. `simurvan_system::arch::Arch` is the one table. Each row names, with
   the standard that fixes it: the removable loader name (UEFI 2.10
   3.5.1.1), other systems' loader names, the root partition type
   (Discoverable Partitions Specification: `8304` / `8305`), the microcode
   packages (none on aarch64), archiso's directory, the kernel image test
   (bzImage `HdrS` at 0x202; arm64 Image `ARM\x64` at 0x38 or EFI zboot
   `MZ` + `zimg`), how a kernel's release is told (setup header; on arm64
   the package's own `/usr/lib/modules/<release>/vmlinuz` with the same
   bytes), where a VM shows (CPU flag; firmware: device tree, `fw-cfg`,
   `/sys/hypervisor`, DMI) and how GPUs are found (PCI class; plus DRM
   cards not on PCI). No other file spells one of these values.
2. `Machine` (system crate) and `Host` (doctor) carry the machine's
   `arch`. The real machine's is the one the program was built for
   (`Arch::HOST`); a test says which machine its fixtures play, so no test
   depends on the host it runs on.
3. The x86_64 row holds exactly the values used before (pinned by
   `the_x86_64_row_is_what_simurvan_always_used` and the package list
   test): nothing changes on x86_64, in behaviour or output.
4. This is a table, not aarch64 install support: the installer's
   preflight still refuses anything but x86_64, now by reading the table.

## Consequences

- An aarch64 machine running the `simurvan` package is judged by its own
  architecture's files; tests install, update and check an aarch64
  fixture end to end.
- A third architecture is one new row; the crate refuses to build for an
  architecture without one (`compile_error!`).
