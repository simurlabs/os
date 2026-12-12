# 0019. A signature missing on a package cache: fetch it again from the archive

- Status: accepted (2026-11-29; the build side in PR #26, the installer and `simurvan update` after it); the script is shipped as `/usr/share/simurvan/bin/pacman-fetch`, not the `/usr/lib/simurvan/pacman-fetch` decision 3, decision 6 and the implementation notes name (audit SY-21)
- Date: 2026-11-29
- Amends: [0012](0012-dated-arch-snapshots.md) (package caches)

## Context
ADR 0012 lets pacman take package files from live Arch mirrors
(`CacheServer`, `PACKAGE_CACHES` in `packaging/snapshot.conf`) before the
archive, because the archive alone stalls. On 2026-11-29 the ISO build
failed twice (PRs #19 and #23, and so `main`) with:

    error: failed retrieving file 'clonezilla-5.20.10-1-x86_64.pkg.tar.zst.sig'
      from fastly.mirror.pkgbuild.com : The requested URL returned error: 404

At that moment `fastly.mirror.pkgbuild.com` answered 200 for the package and
404 for its `.sig`; `geo.mirror.pkgbuild.com` 404 for both; the archive
(`archive.archlinux.org/repos/2026/11/28/extra/os/x86_64/`) 200 for both.
Upstream had moved to a newer clonezilla: a live mirror (or its CDN) is
dropping the old version, signature first.

Why one file fails the whole transaction, from pacman's source
(`lib/libalpm/dload.c`, `sync.c`, master, read 2026-11-29):

- With `SigLevel` requiring package signatures, every package download also
  downloads `<file>.sig` (`download_signature = siglevel & ALPM_SIG_PACKAGE`),
  even though the database already carries the signature (`%PGPSIG%`; the
  snapshot's `extra.db` has it for all 15,302 packages).
- The `.sig` is fetched from exactly the URL the package came from (the
  effective URL plus `.sig`), as a payload with no server list, and it is not
  optional. So a 404 there is final: pacman never asks the next cache server
  or the archive.
- Files downloaded before the failure stay in the cache directory.

This is not a flake that a rerun fixes reliably: any package updated
upstream after the snapshot date can be in this state on a CDN for hours.
It can hit CI, the ISO build, the installer and, as shipped today, an
installed system's update. Making signatures optional would let a database
without `%PGPSIG%` install unsigned packages, so it is not an option.

## Decision
1. **Download first, then act.** Wherever Simurvan's code runs a pacman
   transaction from the snapshot (CI's `use-snapshot.sh`, the ISO build,
   the installer, `simurvan update`), it first downloads the transaction's
   packages only (`pacman -Sw` with the same targets and options, into the
   cache the transaction will read).
2. **If that download fails, download again from the archive alone**: the
   same command with a pacman configuration whose server list is the
   snapshot's without any `CacheServer` line (archive and archive mirrors
   only, same date, same `SigLevel`). Files already in the cache are not
   fetched again, so this second pass fetches only what failed. If it also
   fails, the operation stops with pacman's error, before any package is
   installed.
3. **One implementation**, `packaging/pacman-fetch.sh`, shipped as
   `/usr/lib/simurvan/pacman-fetch` and used by every caller above
   (`simurvan update` calls the shipped one). It prints which pass worked,
   so a cache that keeps failing shows up in logs.
4. **Signatures stay required** everywhere; nothing about trust changes.
   Package caches and their order stay as in 0012.
5. **Tests.** A local test serves a snapshot-like repository and a cache
   over HTTP where the cache has a package but 404s its `.sig`: pacman alone
   fails, `pacman-fetch` succeeds and the files verify; a broken archive
   still fails. The ISO end-to-end test runs on the change.

6. **Order.** First the build side, which is what breaks today: CI's
   `use-snapshot.sh` and the ISO build (`iso/build.sh` fills the package
   cache mkarchiso's pacstrap reads). Then, in a second pull request, the
   installer (before archinstall, for its package list) and
   `simurvan update`, together with shipping `/usr/lib/simurvan/pacman-fetch`
   in the `simurvan` package.

## Implementation notes (installer, `simurvan update`)
- The installer resolves the new system's packages as for an empty root
  (`pacman --root` with a copy of the synced databases), downloads them with
  pacman-fetch into the live system's cache (RAM: the archiso overlay is
  grown for it), and puts `CacheServer = file:///var/cache/pacman/pkg`
  first in the live server list, which archinstall's pacstrap reads; the
  line is removed from the new system's copy. When free memory is less
  than the download plus 1 GiB, it says so and archinstall downloads as
  before.
- `simurvan update` runs `/usr/lib/simurvan/pacman-fetch -u` after syncing
  and before the snapshot; a system whose simurvan predates it skips the
  step.

## Consequences
- One missing signature on a live mirror costs one more download from the
  archive, not a failed build, install or update.
- The archive is still the last resort; when it is down too, the operation
  fails before changing anything, as today.
- Every transaction downloads in a separate step first; `simurvan update`
  does it before it takes its snapshot, so a failed download no longer
  leaves an unused snapshot behind.
- If pacman later retries a missing signature on the next server, this ADR
  can be revisited; the download-first step is still worth keeping.
