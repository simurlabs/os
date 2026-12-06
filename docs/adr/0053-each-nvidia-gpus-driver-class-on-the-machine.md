# 0053. Each NVIDIA GPU's driver class, named on the running machine

- Status: proposed (2026-12-06); NVIDIA step N1
- Date: 2026-12-06
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (decision 3: NVIDIA by device id, from NVIDIA's own lists), [0043](0043-simurvan-nonfree.md) (`[simurvan-nonfree]`, the 580 branch), [0044](0044-the-table-is-held-to-the-kernel.md) (every id NVIDIA's open modules support is taken), [0045](0045-driver-cache-on-the-iso.md) (NVIDIA is not in the ISO's cache: first boot with a network, retried), [0046](0046-every-boot-looks-again.md) (doctor's device checks), [0047](0047-brand-hardware-rows.md) (VA-API, suspend services)

## Context

The driver choice per NVIDIA generation is already decided and built:
ADR 0042 decision 3 reads a GPU's generation from its PCI device id, never
its name, in the hardware table's `nvidia-driver` group
(`system/usr/share/simurvan/config/hardware.toml`):

| Generation | Device ids (vendor `10de`, display class) | Driver | Source |
|---|---|---|---|
| Turing and newer (Ampere, Ada, Blackwell, GB10 on x86_64) | `0x1e00`–`0xffff` | `nvidia-open`, `nvidia-utils` (Arch) | NVIDIA open-gpu-kernel-modules README 620.85.02: 843 ids, `0x1e02` (TITAN RTX) to `0x31c3` (GB300); every pre-Turing id is below `0x1e00` |
| Maxwell, Pascal, Volta | the 160 ids `0x1340`–`0x1df6` listed one by one | NVIDIA's 580 legacy branch, `nvidia-580xx` and `nvidia-580xx-utils` from `[simurvan-nonfree]` (ADR 0043) | download.nvidia.com/XFree86/Linux-x86_64/580.196.07/README/supportedchips.html (Appendix A, ids below `0x1e00`) |
| N1X (RTX Spark) and GB10 on aarch64 | `0x2e03`, `0x2e06`, `0x2e12`, `0x2e13` | none yet (a placeholder row: its kernel is later work) | open-gpu-kernel-modules README 620.85.02 |
| Kepler and older, and any id on neither list | the rest | nouveau, nothing installed | 580.196.07 README (Kepler is on the 470 legacy list, not 580's) |

This decision re-decides none of that. What the running machine lacked:

1. **Nothing on the machine named a GPU's class.** `simurvan hardware
   plan` shows the plan's rows, but the machine report
   (`/etc/simurvan/machine.txt`, written at every boot) listed only DRM
   cards, by vendor. An NVIDIA GPU that nothing binds has no DRM card, so
   the report did not mention it at all.
2. **doctor misread the most likely NVIDIA mistake.** Arch replaced its
   `nvidia` package with `nvidia-open` (`nvidia-open` 620.73.04-2:
   `replaces nvidia<=580.119.02-2`), so `pacman -S nvidia` on a Maxwell,
   Pascal or Volta GPU installs open modules that need Turing's GSP
   processor and cannot drive it, and `nvidia-utils` blacklists nouveau
   (Arch's `nvidia-utils.conf`: `blacklist nouveau`, read 2026-12-06 at
   gitlab.archlinux.org/archlinux/packaging/packages/nvidia-utils). The GPU
   ends with no driver. doctor said "the GPU has no driver" or "restart to
   use it", neither of which helps. The same holds for a 580 or open
   driver on a Kepler GPU.
3. **CUDA's note pointed at ADR 0005**, whose graphics scope ADR 0042
   ended.

## Decision

1. **One picker, and the table is its only list.**
   `simurvan_install_core::nvidia::class_in(table, device, arch)` builds a
   machine with one NVIDIA display device of that id, runs the table's own
   matcher on it (`plan_for`, the install's matcher), and names the
   `nvidia-driver` row that took it as a `Class` (`Open`, `Legacy580`,
   `N1x`, `Nouveau`). No device id is written in Rust. A test holds that
   every row of the group is a class and back, so a new row cannot be
   added without its class. Ids are tested at each edge of each list
   (`0x1e00`, `0x1e02`, `0x31c3`, `0xffff`; `0x1340`, `0x1df6`; Kepler's
   `0x1184`; `0x133f` and `0x1dff`, unlisted ids between listed ones, are
   nouveau: never guessed).
2. **A generation is the same on every architecture.**
   `nvidia::generation(id)` reads the class with the x86_64 rows, where
   every generation has its row. On aarch64 the table gives a Turing GPU
   nouveau (Simurvan installs no NVIDIA driver there), but NVIDIA's open
   modules could drive it: what certainly cannot drive a GPU is judged by
   its generation, not by what Simurvan installs on that architecture.
3. **The machine report names each NVIDIA GPU.** `simurvan machine
   detect` adds one line per NVIDIA display device on the PCI bus, with or
   without a DRM card: `nvidia <slot> 10de:<id> <row> <driver it takes>
   bound: <driver now | no driver>`. Readers of `machine.txt` take lines by
   their first field and skip others, so no reader changes.
4. **doctor names a driver that cannot drive the GPU's generation.** The
   `renderer` check, for an NVIDIA GPU not on `nvidia`, warns when a
   kernel module package that certainly cannot drive its generation is
   installed: `nvidia-open`/`nvidia-open-dkms` on Maxwell, Pascal or
   Volta; those and `nvidia-580xx`/`nvidia-580xx-dkms` on Kepler and
   older. It names the generation, the package, what is bound, and the
   driver the GPU takes; the hint removes the package with its user space
   (`nvidia-utils` or `nvidia-580xx-utils`, which keeps nouveau off) and
   restarts. Arch's `nvidia` and `nvidia-dkms` are never judged: what they
   drive depends on their version. A GPU already on `nvidia` works and is
   never judged. The right driver installed but not bound keeps the
   existing "restart to use it".
5. **CUDA's note** says what is true now: Arch's `cuda`, which runs on
   NVIDIA's driver and never on nouveau. Still never installed by default
   (ADR 0028).
6. **The support matrix stays honest** (`docs/HARDWARE.md`): every NVIDIA
   generation is *matched* (recognised by id, tested on recorded machines
   and here on every id edge), none is *verified*: no hardware report from
   a real NVIDIA machine has been read. The matrix says how each driver
   reaches the machine and what Secure Boot does today.

## What N1 does not change, and what stays open

- **Installing** is unchanged: ADR 0042 H2, ADR 0043 and ADR 0045 already
  install `nvidia-open` (Arch) and the 580 branch (`[simurvan-nonfree]`,
  unmodified NVIDIA code with its LICENSE) at the first boot with a
  network, retried after 2, 5, 15, 30, then 60 minutes, with one
  notification that says what waits. NVIDIA stays out of the ISO's cache
  (ADR 0045 option B).
- **Secure Boot**: Saman decided (2026-12-04) that a machine-local key of
  the machine's own signs the UKI and NVIDIA's modules, never a silent
  block. It is not built: the install still stops with Secure Boot on
  (ADR 0025) and NVIDIA's modules are unsigned. doctor's hint keeps saying
  that Secure Boot must be off. Its own ADR comes with the step that
  builds it.
- **N1X / GB10 on aarch64** (its kernel), **real-hardware reports**, and
  very old machines (BIOS-only firmware, which the install stops on) are
  later NVIDIA steps.

## Consequences

- A person who installs `nvidia` on a GTX 1080 is told why the GPU has no
  driver and exactly what to remove, instead of "restart".
- `machine.txt`, which a bug report sends, now says which NVIDIA driver
  class Simurvan gives each GPU and what is bound, including a GPU with no
  driver at all.
- doctor now links `simurvan-install-core` (it reads the embedded table);
  no new external crate.
- The table stays the one place an NVIDIA id lives. When NVIDIA moves a
  generation to a legacy branch, the table's row changes and the picker,
  the report and doctor follow; the class test fails until the row is
  given its class.

## Measured

Unit tests only (no NVIDIA GPU in CI's virtual machines): picker classes at
every list edge on x86_64 and aarch64; report lines from a recorded PCI
bus; doctor on a Pascal with `nvidia-open`, a Kepler with `nvidia-580xx`,
a Pascal with the right driver not yet bound, and a GPU on `nvidia`.
