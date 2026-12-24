# ADR 0310: The boot disk is found through device-mapper, in sysfs

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0099 (a boot disk not found refuses every removable disk), ADR 0175 (an ISO file on a stick after copytoram)
- Changes files: `crates/simurvan-install-core/src/disks.rs` (`boot_disk`, new `whole_disk`), `crates/simurvan-installer/src/main.rs` (`--disks`), `tests/e2e/medium-x86_64.sh` and `tests/e2e/qmp_diag.py` (every stick reaches the disk list); tests in each

## Context

The installer refuses the disk the ISO runs from, so the stick is never
erased under the running system. `boot_disk` found that disk with
`lsblk -n -d -o PKNAME <medium>`: one step up from a partition.

Started from a Ventoy stick in its normal mode, the medium is Ventoy's
device-mapper device, `/dev/mapper/ventoy`, which maps the ISO file's
blocks from the stick. `lsblk -d` (no dependencies) names no parent for a
device-mapper device: `lsblk -dnro TYPE,PKNAME /dev/mapper/root` prints
`crypt` and nothing else (util-linux 2.42). `boot_disk` then took the
mapper itself as the boot disk. That is worse than not knowing: with a
boot disk "found", ADR 0099's net (refuse every removable disk when the
boot disk is unknown) stays off, and the stick under the mapper, which is
no disk the list calls the boot disk, could be offered as a target.

Ventoy 1.1.18 also maps its data partition as `/dev/mapper/VentoyPart`,
and a stick's data may sit under LUKS or LVM: one hop is never enough.

## Decision

1. `whole_disk(dev)` walks sysfs, not lsblk: the kernel name behind the
   device (`/dev/mapper/ventoy` links to `../dm-0`); a partition's parent
   (`/sys/class/block/sdb1` links into `…/block/sdb/sdb1`); under a
   device-mapper or RAID device, the whole disk under each of its
   `slaves`, which must all be the same disk. Nothing under it: it is a
   whole disk.
2. Anything uncertain is `None`: a device not in sysfs, a stack resting on
   more than one disk, deeper than 8 layers (a loop of layers ends there).
   `None` keeps ADR 0099's net on: every removable disk is refused.
3. `boot_disk` uses it for every medium, and for the disk holding an ISO
   file behind a loop device (ADR 0175), so a Ventoy stick is the boot
   disk whichever way it was mapped.
4. `simurvan-installer --disks` prints what the disk screen would offer,
   one line a disk: `boot <disk>`, then `disk <path> offered` or
   `disk <path> refused: <why>`.
5. The medium E2E gives each VM an internal disk (`/dev/vda`, 24 GiB) and,
   once the live system is up, asks it on tty2 (`qmp_diag.py`,
   `QMP_DIAG_MODE=disks`): every stick, Ventoy included, must be the boot
   disk, refused as "the Simurvan ISO runs from this disk", and `/dev/vda`
   offered.

## Consequences

- From a Ventoy stick the install lists the machine's disks and never the
  stick, in both Ventoy layouts and under LUKS or LVM.
- A medium whose disk cannot be told refuses every removable disk, as
  before; it is never named as a disk it is not.
- The medium E2E now reaches the disk list on every kind of stick, not
  only the live system's first network request.

## Tests

Unit (`disks.rs`): `whole_disk` through a partition, Ventoy's mapper over
the disk, `VentoyPart` and LUKS over a partition, LVM over LUKS (two
layers), a volume over two disks (none), a device not in sysfs (none), a
loop of layers (none); `boot_disk` from `/dev/mapper/ventoy` is the stick,
which fails before this change. `--disks` text (installer). The medium
E2E's disk check and `qmp_diag.py`'s disks mode (`tests/qmp_diag_test.sh`).
