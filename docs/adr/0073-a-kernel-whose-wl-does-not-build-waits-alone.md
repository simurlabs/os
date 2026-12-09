# 0073. A kernel whose `wl` does not build waits alone, and `wl` comes with the first network

- Status: accepted (2026-12-07 22:09 +0330, Saman: "whatever is truly stable for the system and makes our OS distinctive; I trust the recommendations and agree")
- Date: 2026-12-07
- Number: drafted as 0069; renumbered 0073 on 2026-12-09 before merge, since 0069 is the installer summary ADR already on main (no decision changed).
- Amends: [0068](0068-every-machine-gets-its-hardwares-workaround.md) decision 3 (what a kernel whose `wl` module does not build holds back; where `broadcom-wl-dkms` reaches the machine), [0045](0045-driver-cache-on-the-iso.md) decision 1 (what the driver cache leaves out)
- Builds on: [0043](0043-simurvan-nonfree.md) decision 6 (a kernel update waits for its modules), [0044](0044-the-table-is-held-to-the-kernel.md) (every id the kernel drives is decided)

## Context

Building ADR 0068 decision 3 (Broadcom `wl`) left four questions to
Saman, each with a recommendation. He took all four at 22:09.

Two only settle how decision 3 reads the snapshot, and change nothing it
says:

- **`wl`'s ids.** `wl`'s own PCI alias is every network controller of
  class `0x0280`; the devices it drives are the table of `wlc_chipmatch`
  in Broadcom's binary object, `wlc_hybrid.o_shipped` (82 ids in
  6.30.223.271-50). `packaging/broadcom-wl-ids.py` reads that table from
  the snapshot's package, the same every time (a second regeneration of
  `linux.tsv` is byte-for-byte the first), and refuses a binary of any
  other shape.
- **`b43` and `b43legacy`.** Their firmware is in no package (it is cut
  out of Broadcom's own driver by `b43-fwcutter`), so they drive nothing
  on a Simurvan machine. The chips whose 802.11 core they would take get
  `wl` where `wl`'s table lists them, and are `unsupported` in the
  coverage data otherwise.

Two change what decision 3, and ADR 0045, said.

## Decision

1. **`broadcom-wl-dkms`, `dkms` and `linux-headers` are left out of the
   driver cache.** `linux-headers` alone (73 MiB compressed on
   2026/11/29) is past the cache's 48 MiB, and `dkms` brings the compiler.
   They wait for the first boot with a network, as `simurvan-hardware-later`
   gives every row the medium lacks (ADR 0045): the notice says the Wi-Fi
   driver for this computer's Broadcom card waits and asks for a network
   cable or a phone's internet shared over USB, the install retries on its
   own, and doctor says where it stands. `iso/driver-cache.conf`'s
   `LEAVE_OUT` names the three, and the install's tests hold the row
   waiting on an offline install.

2. **A kernel update whose `wl` module does not build holds back that
   kernel alone.** ADR 0068 decision 3 held back the whole update. Now,
   when a whole upgrade (`simurvan update`) leaves an installed kernel
   without a `wl` module it had, and that is its only problem, the upgrade
   is undone as before and then made again, in a new snapshot pair with
   the same health check and undo, with that kernel's package and its
   headers left as they are (`pacman --ignore <pkgbase>,<pkgbase>-headers`).
   Everything else is updated; the machine keeps the kernel whose `wl`
   works. The update says which kernel waits and why, the hardware record
   keeps it (the row's `held`), and doctor's `hardware` and `wifi` checks
   and the desktop's notice say it, with what clears it. Every later
   upgrade tries the kernel again; the first one whose `wl` builds takes
   it, and the record's `held` goes. An update that only adds packages
   (`--add`, as `simurvan-hardware-later` runs) or only settings is undone
   whole, as before: it brings no kernel to leave out.

3. **A `wl` that does not build the first time is said, not undone.** When
   an install or the first boot with a network brings `broadcom-wl-dkms`
   and DKMS cannot build `wl`, nothing was taken away from the machine:
   the packages stay, the row is `pending` in the record with the kernel
   and the reason (headers missing, or the build failed and where its log
   is), and doctor and the notice say it. The install and the update
   agree on this; neither retries a build that only a new package or
   kernel can change.

## NVIDIA

ADR 0043 decision 6 is unchanged here. NVIDIA's prebuilt `nvidia-580xx`
depends on exactly `linux=VERSION`, so pacman itself refuses a new `linux`
before the nonfree job has published modules for it, at the download step,
before any snapshot: nothing is undone because nothing started, and the
whole update waits (for one run of the nonfree job). Holding back only the
kernel there would mean leaving out `linux`, its headers and the NVIDIA
packages that depend on it, which is a different change with its own
review; it is not made here. NVIDIA through DKMS on a hardware kernel
(ADR 0068 decision 4) is built in the kernels' pull request, which will
say whether it takes this decision's kernel-only hold.

## Consequences

- A `wl` machine can run for a while on an older kernel than its
  snapshot's, with everything else current. Arch supports a held kernel
  (pacman's `--ignore` is what it is for), and the kernel is the stock
  one the machine booted with; doctor says it on every run until it moves.
- A kernel held this way is not a partial upgrade of the kind ADR 0012
  avoids for packages added on their own: the held packages are the
  kernel and its headers, which nothing else depends on by version on a
  `wl` machine without NVIDIA's prebuilt modules. On a machine that has
  both, the NVIDIA dependency makes pacman refuse the second try, which
  is undone like any failed update and said with its reason.
- The first boot of a Broadcom `wl` machine installed from the medium has
  no Wi-Fi until a network is there some other way. The notice says what
  to do; doctor's `wifi` check says it too.

## Rollback

Reverting this ADR's code brings back ADR 0068's whole-update hold and
caches nothing new (the three packages were never cached). A machine that
holds a kernel keeps running it; its next whole upgrade either builds `wl`
for the new kernel or is undone whole.
