# 0016. aarch64: a signed, dated copy of the install set, hosted on GitHub

- Status: accepted (2026-11-29; may be revised by a later ADR)
- Date: 2026-11-29
- Extends: [0012](0012-dated-arch-snapshots.md) (dated snapshots) to aarch64,
  [0004](0004-own-package-repo.md) (own repository)

## Context
ROADMAP phase 1 asks for aarch64 packages in the repository. ADR 0012 pins
x86_64 to the Arch Linux Archive, and that does not carry over:

- **Arch has no official aarch64.** archive.archlinux.org is x86_64 only.
  Arch Linux Ports (ports.archlinux.page) has no RFC and no Arch signatures.
- **No aarch64 base keeps dated snapshots we can reach.** Both candidates
  serve only their latest state. The community archive of Arch Linux ARM
  (tardis.tiny-vps.com/aarm) did not answer from our build environment
  (2026-11-29), so we cannot depend on it.
- **The candidates** (measured 2026-11-29 against our x86_64 snapshot
  2026/11/28, by name and version from each repository's database):

  | | Arch Linux ARM (ALARM) | Arch Linux Ports, drzee.net |
  |---|---|---|
  | Built from | its own fork of the PKGBUILDs | Arch's PKGBUILDs |
  | Same version as x86_64 | 12,849 of 13,251 shared (97.0%) | 15,381 of 15,454 shared (99.5%) |
  | glibc | 2.43, one release behind | 2.44, same |
  | hyprland, qt6, quickshell, mesa, systemd, pacman | same | same |
  | CPU baseline | ARMv8.0 | ARMv8.2 (no Raspberry Pi 4) |
  | Signatures | signed databases | package `.sig` files, key `9B2C213B21883BB65CE2FB900CF25682E6BA0751`; database unsigned (`extra.db.sig` returns 403) |
  | Maintainers | an established project | independent individuals |

  ALARM's advantages are older boards and Apple Silicon (a downstream
  Apple Silicon project builds on ALARM; the third-party distro took ALARM
  for aarch64 on 2026-10-20). ADR 0005 supports Intel and AMD graphics only until 1.0-beta,
  so neither counts for us yet: our aarch64 targets are virtual machines
  (UTM, Parallels, cloud) and the arm64 runner.
- **Hosting.** A full dated copy of drzee's core and extra is 15,459 packages,
  about 110 GiB, and twice as many files with signatures. GitHub Releases
  allows 1,000 assets per release and 2 GiB per file, so it cannot hold it.
  No paid host (Cloudflare R2, a VPS) is available to the project.
- **What we actually install** is much smaller. The dependency closure of the
  ISO installer's set on drzee (base, linux, linux-firmware, btrfs-progs,
  networkmanager, pipewire, zram-generator, efibootmgr,
  `installer/packages/base.txt` and the `simurvan` package's depends) is
  402 packages and 1.11 GiB: 159 from core, 243 from extra.
- e2e.yml already runs on GitHub's arm64 runner, but its root filesystem is
  ALARM's unpinned `ArchLinuxARM-aarch64-latest.tar.gz`: it does not test
  what we would ship.

## Decision
1. **Base: Arch Linux Ports from drzee.net.** It builds Arch's own PKGBUILDs,
   so one snapshot date gives the same versions on both architectures, and a
   test on x86_64 says something about aarch64. The fingerprint of drzee's
   key is pinned in `packaging/aarch64.conf`.
2. **We copy only what we install, for each date.** CI computes the
   dependency closure of the installer's set (the list above, plus anything
   added to `packaging/aarch64-extra.txt` by pull request) against drzee's
   databases, and copies those packages into two repositories that mirror
   upstream's split: `[simurvan-core]` and `[simurvan-extra]`.
3. **Each date is two immutable GitHub releases** in `simurlabs/pkgs`:
   `aarch64-core-YYYY.MM.DD` and `aarch64-extra-YYYY.MM.DD`. Each holds up to
   about 495 packages under the 1,000-asset limit (402 today, split 159 and
   243). Every copy fails if a repository would pass 900 assets, so the
   limit is met by a new ADR, never by dropping packages.
4. **Verification, then our signature.** For every file the copy checks the
   SHA-256 in drzee's database and drzee's detached signature against the
   pinned key, then signs the file and the new databases with our key
   (`REPO_KEY_FPR`). Users trust one key, ours; a file whose upstream
   checks fail stops the copy.
5. **Only our repositories on aarch64.** pacman.conf on aarch64 lists
   `[simurvan]`, `[simurvan-core]` and `[simurvan-extra]`, never a live
   drzee repository, so there is no partial upgrade. A package outside the
   closure is added by pull request to `aarch64-extra.txt`.
6. **Same date mechanism as x86_64.** `simurvan-snapshot` ships, per
   architecture, the server list for its date (on aarch64, the two releases
   above), and `simurvan update` moves to a new date the same way. A date
   only moves forward, in a pull request whose tests pass on it.
7. **Version gate.** drzee is live, so the aarch64 copy is taken when the
   date pull request runs. CI compares it with the x86_64 snapshot of that
   date: glibc, linux-api-headers, systemd, pacman, mesa, qt6-base,
   hyprland and quickshell must match, and every other difference is listed
   in the pull request.
8. **Our own packages** (`[simurvan]`) are built on GitHub's arm64 runner
   against the pinned copy and published to their own releases,
   `testing-aarch64` and `stable-aarch64`; the x86_64 tags and the layout
   (`Server = $REPO_URL/<channel>`) do not change, before or after the first
   stable publish (2026-12-06).
9. **Order.** Nothing for aarch64 is published until e2e.yml builds its root
   filesystem from the pinned copy, not the ALARM tarball, and passes on
   it. The ISO stays x86_64. aarch64 is labelled preview until a free
   mirror (a university or mirror network) carries the full repositories.

## Consequences
- An aarch64 machine runs exactly the files our tests ran, signed by our
  key, with versions that match x86_64 except where the pull request lists
  a difference.
- aarch64 users can install only the closure and what `aarch64-extra.txt`
  adds; anything else waits for a pull request or a full mirror.
- About 1.1 GiB of release assets per date. Pruning dates older than
  stable's is the same later change as for `candidates` (ADR 0013).
- We depend on drzee.net staying up long enough to copy each date; once
  copied, a date no longer depends on it. If drzee stops, ALARM is the
  fallback base, through a new ADR.
- ARMv8.0 boards (Raspberry Pi 4) and Apple Silicon are out of scope until
  ADR 0005 is revisited.
- This ADR is proposed and may change, for example when a full mirror
  becomes available.
