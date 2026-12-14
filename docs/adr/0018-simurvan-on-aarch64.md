# 0018. `[simurvan]` on aarch64: build, channels and pacman.conf

- Status: accepted (2026-11-29)
- Date: 2026-11-29
- Extends: [0016](0016-aarch64-packages.md) (decisions 5, 6, 8),
  [0017](0017-aarch64-lock-and-publication.md)

## Context
The aarch64 copy of the base for 2026/11/28 is published and verified
(`aarch64-core-2026.11.28`, `aarch64-extra-2026.11.28`: every SHA-256 equals
`packaging/aarch64.lock`, databases signed by our key). What 0016 still
leaves open:

- **Where `[simurvan]` is built.** GitHub has arm64 runners
  but no Arch Linux arm64 container image. The e2e job
  already builds an aarch64 Arch root from the copy with pacstrap
  (`packaging/aarch64-rootfs.sh`).
- **What is built.** `simurvan` (Rust) and Simurvan's Quickshell (ADR 0015)
  are per architecture; the copy has no Quickshell of its own (it is ours,
  not upstream's, and the version gate lists it as "not in the copy").
  `simurvan-keyring` and `simurvan-snapshot` are `any`.
- **What an aarch64 `pacman.conf` says.** On x86_64, `[core]`, `[extra]` and
  `[multilib]` include `/etc/pacman.d/simurvan-archive`, the dated archive
  list `simurvan-snapshot` owns, and `[simurvan]` is
  `Server = $REPO_URL/<channel>`. On aarch64 there is no archive and no
  official Arch: 0016 says only `[simurvan]`, `[simurvan-core]` and
  `[simurvan-extra]`, with the date chosen by `simurvan-snapshot`.
- **Immutability.** 0013 and 0017: a published package file or date never
  changes; a change is a new version or a new date.

## Decision
1. **Build in an Arch root made from the copy.** On GitHub's arm64 runner
   (in the e2e job's container), `aarch64-snapshot.sh all` takes the
   lock's files (our published release; SHA-256 against the lock), signed
   with a throwaway key only for this root; `aarch64-rootfs.sh` pacstraps
   `base-devel`, `git` and every `depends`/`makedepends` of our PKGBUILDs;
   `packaging/build-packages.sh --quickshell` runs inside it (arch-chroot),
   with the copy as its only repositories. Nothing from a live mirror goes
   into a package; only cargo's crates come from the network, pinned by
   `Cargo.lock` as on x86_64.
2. **Channels `testing-aarch64` and `stable-aarch64`** are releases of
   `simurlabs/pkgs` with the same database name (`simurvan`) and the same
   publisher (`publish-github.sh`), which now accepts them. aarch64 builds
   `simurvan` and `quickshell` for `aarch64` and the `any` packages again;
   an `any` file already in that channel with the same contents is kept,
   exactly as on x86_64. The x86_64 channels, tags and files do not change.
3. **When.** Pull requests that touch the build build it and publish
   nothing. After CI passes on `main` (as `packages.yml`) or by hand, the
   same build is signed with the repository key and published to
   `testing-aarch64`. `stable-aarch64` comes only by promotion, when 0013's
   lock and soak are extended to it in a later change; until then it does
   not exist and no machine points at it.
4. **The date on aarch64** is still `simurvan-snapshot`'s. It also ships,
   for aarch64, `/etc/pacman.d/simurvan-aarch64-core` and
   `/etc/pacman.d/simurvan-aarch64-extra`, each
   `Server = $REPO_URL/aarch64-<repo>-<date>` (and the same path on every
   mirror). x86_64 ignores them. A new date is a new `simurvan-snapshot`,
   as today.
5. **`pacman-repo.sh` on aarch64** (pacman's `Architecture`, else
   `uname -m`) writes, inside its marked block, `[simurvan]`
   (`Server = $REPO_URL/<channel>-aarch64`), `[simurvan-core]` and
   `[simurvan-extra]` (`Include` the two files above), all
   `SigLevel = Required DatabaseRequired`, and comments out Arch's
   `[core]`, `[extra]` and `[multilib]` sections, since no Arch server
   exists for aarch64 and a live Ports mirror would make a partial upgrade.
   Without the two files it changes nothing and says why. x86_64 output is
   byte for byte what it is today (tested).
6. **Order.** Step 4 is decisions 1 to 3 (build and `testing-aarch64`).
   Step 5 is decisions 4 and 5, together with e2e installing `[simurvan]`
   from the aarch64 build instead of copying the binary in. Until step 5
   lands, `testing-aarch64` is published but nothing reads it.

## Consequences
- An aarch64 machine gets our packages built against exactly the copy it
  runs, and its `pacman.conf` can only reach our signed repositories.
- `simurvan-snapshot` gets a new pkgrel for the aarch64 lists; x86_64
  systems receive two unused files.
- A second build per merge, about as long as x86_64's Quickshell build,
  on free arm64 runners.
- aarch64 stays preview (0016, decision 9).

## Implementation notes (step 5, 2026-11-29)
- `pacman-repo.sh` switches Arch's sections off by prefixing each of their
  active lines with `#aarch64-off: `: they stay readable, a second run is
  byte for byte the same, and the block keeps its place. A hand-written
  `[simurvan-core]` or `[simurvan-extra]` is replaced by the marked block.
  x86_64 output is compared with fixtures written by the script before this
  change (`tests/fixtures/pacman-repo`).
- `simurvan doctor`'s `arch-snapshot` check follows the aarch64 layout
  (the two lists must name a server, no Arch section may be on next to the
  copy, the day must not be too old) instead of warning about live mirrors.
- e2e builds `simurvan` for aarch64 with `build-aarch64.sh`, installs it
  from a `[simurvan]` repository, writes `pacman.conf` with the installed
  `pacman-repo.sh`, syncs the published `testing-aarch64`,
  `aarch64-core-<date>` and `aarch64-extra-<date>` databases with the
  repository key from `simurvan-keyring`, and checks in the VM that
  `simurvan` is the aarch64 package and doctor accepts the base.
