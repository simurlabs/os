# 0045. The ISO carries the drivers; what does not fit installs at the first boot with a network

- Status: proposed (2026-12-04; Saman chose option B: cache everything but NVIDIA and Marvell)
- Date: 2026-12-04
- Builds on: [0042](0042-the-machine-says-what-it-needs.md) (the hardware table; this is its step H2c, "the ISO's offline cache of every package the table names"), [0043](0043-simurvan-nonfree.md) (`[simurvan-nonfree]`), [0044](0044-the-table-is-held-to-the-kernel.md) (the table held to the snapshot's kernel), [0027](0027-image-install-rescue-and-verified-boot.md) (the install from the system image, which downloads nothing), [0037](0037-fast-pull-request-builds-release-compression.md) (release and fast compression)
- Measured: a pull request's ISO (fast compression) of 2120 MiB with the driver cache; the cache itself 35 MiB. The release ISO's size is not measured yet: only the release build on main measures it.

## Context

An install from the system image (ADR 0027) downloads nothing. Until now a
row of the hardware table whose packages the image lacks (Intel's media and
Vulkan drivers, `thermald`, `vpl-gpu-rt`, `libcamera`, `bolt`, NVIDIA's
driver, Marvell's Wi-Fi firmware, ...) was written down as pending and
nothing installed it: the person had to find out, connect, and run
something. ADR 0042 promised the opposite: a machine without a network
gets its drivers too.

The ISO is published as one GitHub release file, and GitHub refuses one of
2 GiB or more. Measured on the 2026/11/29 snapshot, compressed, x86_64:

| What | MiB |
|---|---|
| ISO before this change (release compression) | 1907 |
| GitHub's limit for one release file | 2048 |
| Room left | 141 |
| Every package the table can give, with the dependencies the image lacks | 460 |
| of which `nvidia-utils` + `nvidia-open` (with their EGL libraries) | 347 |
| of which `linux-firmware-marvell` | 78 |
| everything else | 35 |

Everything (A) does not fit: 1907 + 460 is over the limit. Everything but
NVIDIA (≈113 MiB) fits but leaves ≈28 MiB for the snapshot's growth, which
one kernel or firmware move can take.

## Principle

Saman (2026-12-04): Simurvan should be distinctive, very easy for the
person using it, and beautiful. A driver is not something the person
should have to know about, look for, or type for.

## Decision

1. **The ISO carries a driver cache (option B).** `iso/driver-cache.sh`
   puts under `simurvan/drivers/` every package of Arch's repositories the
   hardware table can give on x86_64, with every dependency the system
   image lacks, except what `iso/driver-cache.conf` leaves out:
   `nvidia-open`, `nvidia-utils`, `linux-firmware-marvell`, and
   `nvidia-prime` (the hybrid row's `prime-run`), which needs
   `nvidia-utils`: a package that brings one left out is left out too,
   named in the file, and the build refuses one that is not. Nothing
   `lib32-`. Every file is Arch's own, from the snapshot, beside its
   packager's signature, each signature checked at build time; the build
   proves that pacman resolves each table package from the cache onto the
   image with no repository at all, and `iso/build.sh` fails when any cache
   file or signature is not in the medium's signed manifest.
   `simurvan-installer --table-packages` gives the build the table's list,
   so the cache follows the table without a second list to keep.

2. **Signed twice at install.** The installer reads the cache only through
   the medium's manifest, whose signature is checked again first; each
   file is checked against it as it is copied into the new system's
   package cache; pacman installs them with `LocalFileSigLevel = Required`,
   so each package's own signature is checked against Arch's keyring too.
   A changed file is never copied. A bad manifest signature or a medium
   without a cache is not a failed install: those rows wait (decision 4).

3. **A size margin, not just the limit.** A release ISO must be at least
   `ISO_MARGIN_MIB` = 64 MiB under 2048 MiB (`iso_size_check`,
   `iso/compression.sh`); the cache alone may not pass `CACHE_MAX_MIB` =
   48 MiB. A snapshot move that grows the ISO, or a package that suddenly
   grows, turns the build red while there is still room to decide what to
   leave out, instead of a release that cannot be uploaded. A fast ISO
   keeps its 2900 MiB bound (ADR 0037).

4. **What is not cached installs at the first boot with a network.** The
   install records each row it could not apply from the image or the
   cache as `later` (`hardware-plan.json` format 4: `cached`, the packages
   installed from the cache, and `later`, the packages that wait) and
   enables `simurvan-hardware-later.timer` only then. Its service
   (`/usr/share/simurvan/bin/hardware-later`) runs a minute after boot and
   a minute after each run: with no default route it only says so; with
   one it installs the missing packages through `simurvan update --add`
   (the update's lock, snapshot pair, health check and undo, the machine's
   own Arch snapshot, the row's kernel arguments), adding
   `[simurvan-nonfree]` for that one update when a row needs it
   (`SIMURVAN_NONFREE_WANTED=1`, `packaging/pacman-repo.sh`) and removing
   it again when the update fails. A failure is never a failed unit or a
   failed boot: it is written to `/var/lib/simurvan/hardware-later.state`
   and tried again after 2, 5, 15, 30, then 60 minutes, or at once on a
   new network. When nothing waits the timer disables itself.

5. **The person is told in words, once, in one place.** The desktop starts
   `hardware-notice` (`hypr/autostart.lua`), which ends at once when
   nothing waits. Otherwise it keeps one notification up to date: what is
   missing ("the NVIDIA graphics driver", "the Marvell Wi-Fi firmware"),
   and the one thing to do: connect to a network, or, when the Wi-Fi
   itself waits, a cable or a phone shared over USB. Nothing to type. When
   it is installed it says so once, with a restart to use it, and ends.
   `simurvan doctor`'s `hardware` check reads the record, the state and
   pacman's database (the outcome, not a note of it) and says what waits,
   why, and the one command or action that clears it.

## Consequences

- An offline install of a machine with Intel or AMD graphics, a camera, a
  sensor hub or Thunderbolt gets its drivers at install time. An NVIDIA
  machine draws without NVIDIA's driver until its first network, then gets
  it without the person doing anything; a Surface Pro 4 to 7 needs a cable or a phone
  over USB once.
- The ISO grows by the cache (≈35 MiB measured, ≈1942 MiB estimated); the
  measured size is in the Measured line above.
- `hardware-plan.json` is format 4. The ISO E2E checks format 4 and that
  the VM caches nothing and leaves nothing for later.
- The test of `hardware-later` and `hardware-notice` injects every failure
  (no network, a failed update, a refused nonfree section, a broken
  record); the cache build and the size margin are tested against
  stand-ins (`tests/driver_cache_test.sh`), the real cache by the ISO build.

## Risks

- **No real hardware has been through it.** A VM has no row that fires, so
  the install-from-cache path and the first-boot path are proved by unit
  and shell tests, not on a machine. H3's per-boot check and a hardware
  report from a real NVIDIA and a real Surface are needed before any of it
  is called verified (docs/HARDWARE.md).
- **The margin can be eaten.** 64 MiB is two to three weekly snapshot
  moves of a large kernel and firmware change. When the build goes red the
  choices are: leave out more of the cache, drop something from the image,
  or publish the ISO split; that is a new decision, not a silent change of
  the numbers.
- **A Wi-Fi-only machine whose Wi-Fi waits** (Marvell) cannot fetch its
  own firmware: the notice asks for a cable or a phone over USB, and
  doctor says the same. Carrying Marvell's 78 MiB would leave too little
  margin.
- **NVIDIA's first boot is not its best.** Until the first network the
  machine draws without NVIDIA's driver. The notice says why and what to
  do.

## Amendment (2026-12-18): a release ISO is capped at 8 GiB, not GitHub's 2 GiB

Saman approved (2026-12-18). Decision 3's limit was GitHub's 2 GiB for one
release file. Since ADR 0174 the release ISO is published on archive.org
and the GitHub release holds only its `.sha256`, `.sig` and `.download.md`,
so that limit no longer applies to the ISO. Saman's standing decision is
that an ISO over 2 GiB is fine and that packages are never removed to pass
a size check. The release ISO E2E on main failed at 2249 MiB (ADR 0233's
apps on the medium) against a limit that no longer exists.

- `iso_size_check` (`iso/compression.sh`) now fails a release ISO of
  8 GiB (8192 MiB) or more: a safety cap that catches a build that ran
  away (a duplicated root, an uncompressed image), not a host's limit. It
  still prints the ISO's size and its room under the cap on every build.
- The 64 MiB margin under the limit is dropped from the ISO's check. It
  existed so that a release would turn red before GitHub refused the
  upload; under a runaway cap that is far from any real size it has
  nothing left to warn about. The driver cache's own growth stays held by
  `CACHE_MAX_MIB` (48 MiB), unchanged.
- `ISO_MARGIN_MIB` (64) stays in `iso/driver-cache.conf` for one use only:
  the release medium's bound for the block image (ADR 0089, 2048 MiB less
  it). That bound is kept as it was; see ADR 0089's amendment of the same
  date.
- A fast ISO keeps its 2900 MiB bound (ADR 0037), which comes from its
  medium test's stick, not from GitHub.
- Tested: `tests/driver_cache_test.sh` (2249 MiB and exactly 2 GiB are kept,
  one byte under 8 GiB is kept, 8 GiB and more are refused, the verdict
  names archive.org, `iso/build.sh` calls the check with no margin).

Decision 3 and the Risks above are left as they were written.
