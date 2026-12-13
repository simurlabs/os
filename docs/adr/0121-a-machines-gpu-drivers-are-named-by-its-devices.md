# 0121. A machine's GPU drivers are named by its devices, not only by this boot

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Audit fix SY-18 (low). Amends [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (which drivers the fallback image carries: those bound now) and its fallback fact.
- Does not edit 0035 in place.

## Context

The fallback initramfs is built without `autodetect` and carries the
drivers of this machine's display devices (ADR 0035), from
`simurvan machine gpu-modules`; the state fact `fallback` checks the
built image against the same list, and an image that holds a GPU driver
outside it (`amdgpu`, `i915`, `nouveau`, `radeon`, `xe`) is rebuilt. The
list was the drivers **bound now**. A boot with the display fallback
(`nomodeset`), or one whose GPU driver failed, binds none: the machine's
own `i915` or `amdgpu` counted as another GPU's, the next update rebuilt
the fallback image without it, and nothing put it back once the driver
worked again (no foreign driver, so the fact held). The rescue image lost
the machine's real GPU driver after one bad boot.

## Decision

1. **The list is what is bound and what the devices ask for**: each
   display device's `modalias` (the PCI display controllers, the virtio
   devices under them, the DRM cards' devices) is matched against the
   `alias` lines of every installed kernel's `modules.alias`, as udev
   loads drivers (`modprobe -R`; fnmatch(3) patterns, as kmod matches
   them), and the bound drivers are added as before.
2. **What modprobe.d blacklists is not counted**: a module a `blacklist`
   line names (in `/etc`, `/run`, `/usr/lib` and `/lib` `modprobe.d`, a
   file in an earlier directory hiding the same name in a later one) is
   never loaded by an alias, so `nouveau` beside the NVIDIA driver's
   blacklist is not this machine's.
3. **Every installed kernel's list**, not only the running one's: the
   fallback is built for the installed kernel, and an update may have
   removed the running kernel's modules.
4. The same list feeds the `simurvan-kms` hook and the fallback fact, so
   the image built and the image checked agree.

## Consequences

- After a boot with `nomodeset` or a GPU driver that failed, the
  fallback image keeps the machine's GPU driver and its firmware.
- A machine with a GPU no driver claims (no alias) is as before: the
  boot screen draws on the firmware's framebuffer.
- A hybrid machine's second GPU is named by its alias even when it is
  powered down and unbound; its driver and firmware then stay in the
  fallback image, as they did whenever it was bound.
- Tests: `gpu::tests::a_gpu_no_driver_took_this_boot_is_named_by_its_modalias`,
  `alias_patterns_match_as_fnmatch_does`,
  `an_etc_file_hides_the_packages_blacklist_of_the_same_name`.
- Not proved on hardware: modalias strings in the tests are the format
  the kernel writes (`pci:v…d…sv…sd…bc…sc…i…`), not read from a machine.
