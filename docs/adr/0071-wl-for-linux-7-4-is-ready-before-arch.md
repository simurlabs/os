# 0071. `wl` for Linux 7.4 is ready before Arch's: Simurvan's broadcom-wl-dkms, built and tested, not yet given

- Status: accepted (2026-12-08, Saman: "prepare the Broadcom wl line for Linux 7.4, with a build test in CI; nothing must break") for decisions 1, 3 and 4; decision 2 (giving it to machines) waits for Saman
- Date: 2026-12-08
- Builds on: [0068](0068-every-machine-gets-its-hardwares-workaround.md) decision 3 (Broadcom `wl` through DKMS), [0073](0073-a-kernel-whose-wl-does-not-build-waits-alone.md) (a kernel whose `wl` does not build waits alone), [0043](0043-simurvan-nonfree.md) (what is not free software is published only to `[simurvan-nonfree]`)

## Context

Linux 7.4 (rc6 on 2026-12-06) removed `ndo_do_ioctl` from `struct
net_device_ops` ("net: remove ndo_do_ioctl handler", d98a52ae914e, in
7.4-rc1) and changed cfg80211's `add_key`, `get_key` and `del_key` to take
an `enum nl80211_key_type` in place of `bool pairwise` ("wifi: cfg80211:
add Control Integrity Protocol (CIP) APIs"). Broadcom's `wl` 6.30.223.271,
which the `broadcom-wl` row installs as Arch's `broadcom-wl-dkms`
6.30.223.271-50, no longer builds there (a distribution's bug #1155588: `'const
struct net_device_ops' has no member named 'ndo_do_ioctl'`).

Broadcom has not touched this driver since 2015. Every distribution
carries the same series of kernel patches from Joan Bruguera Micó's
`broadcom-wl-linux-mainline` (github.com/joanbm/broadcom-wl-linux-mainline):
Arch's 001 to 023 are its patches (Arch's `023-linux702.patch` is its
`023-linux702.patch`, the same hunks). Its `024-linux704.patch` (commit
a8652d62, 2026-09-24) is the fix for 7.4; another distribution took it unchanged as
`48-linux74.patch` in broadcom-sta 6.30.223.271-33 (2026-11-29, Eduard
Bloch: "to support Linux 7.4.0-rc4, based on ... 024-linux704.patch",
closes #1155588). The hunks of that distribution's file and Joan's are the same; only
its `amd64/` path prefix differs. Arch's package (still -50, no open
merge request on 2026-12-08) does not have it yet.

Without anything here, ADR 0073 already keeps a `wl` machine's Wi-Fi when
7.4 reaches the snapshot: the upgrade is made again with `linux` and
`linux-headers` held back, and the machine keeps the 7.3 kernel whose `wl`
works, until a later upgrade's `wl` builds. That is the safety net; this
ADR is about not needing it for long.

## Decision

1. **`packaging/broadcom-wl-dkms` is Arch's recipe with one patch more.**
   Arch's 6.30.223.271-50 exactly (its 23 patches, `dkms.conf.in`, the
   blacklist, `prepare()` and `package()`, Broadcom's tarball, all at
   Arch's b2sums), plus `024-linux704.patch` last, at `pkgrel=50.1`. Every
   line of the patch is under `LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4,
   0)` (or `<` around the ioctl), so on 7.3 and the LTS the compiler sees
   Arch's source; the workflow below proves it. `50.1` sorts after Arch's
   50 and before an Arch 51, so the day Arch ships its own fix, Arch's
   package is the newer one.

2. **It is not given to machines yet; Saman decides how.** It is not free
   software (Broadcom's `wlc_hybrid.o_shipped`), so by ADR 0043 it could
   only be published to `[simurvan-nonfree]`, never `[simurvan]` or the
   Codeberg mirror. Giving it means: `NONFREE_PACKAGES` names it, the
   Packages workflow's nonfree job builds and publishes it (its check is
   NVIDIA's set for the snapshot's `linux` today), the `broadcom-wl` row
   names it as `nonfree`, and `pacman-repo.sh` writes `[simurvan-nonfree]`
   on `wl` machines (it is read before Arch's repositories, so its
   `broadcom-wl-dkms` is the one pacman takes, whatever Arch's version).
   That changes the nonfree job, the install path and what every `wl`
   machine runs, so it is its own pull request, after Saman chooses (see
   *Open question*). Until then the row gives Arch's package, as before,
   and `tests/broadcom_wl_test.sh` holds that.

3. **A workflow builds `wl` both ways on real kernels.** *Broadcom wl*
   (`.github/workflows/broadcom-wl.yml`, `tests/broadcom_wl_build.sh`),
   on every pull request that changes the recipe, `build-packages.sh` or
   the snapshot:
   - on the snapshot's `linux` and `linux-lts` headers, Arch's package and
     Simurvan's each build `wl` with `dkms build`, and the four C files as
     kbuild preprocesses them are the same for both but for line numbers
     (024 adds lines above code it leaves alone; only lines that carry
     `__FILE__` with `__LINE__` may differ, and only in their numbers);
   - on Linux 7.4 (the pinned rc6 tarball, sha256 checked, configured
     with the snapshot `linux`'s `.config` and prepared for external
     modules), Arch's must fail, on `ndo_do_ioctl`, and Simurvan's must
     build. When Arch's builds there, the job fails and says the check is
     out of date: that is the sign Arch has the fix and decision 2 may be
     moot.
   The 7.4 job is blocking: the tarball is pinned by its hash, so nothing
   moves under it. Moving it to a later rc, or to 7.4, is a one-line change
   by hand.

4. **ADR 0073's hold-back is unchanged** and stays the safety net: if
   Simurvan's package is ever given and a later kernel breaks it too, the
   kernel waits alone as before.

## Open question (Saman)

How should `wl` machines get a `wl` that builds on 7.4?

- **A. Publish it now** to `[simurvan-nonfree]` and have the row install it
  (the steps of decision 2). 7.4 then reaches `wl` machines with no kernel
  held. Cost: Simurvan carries a nonfree package and its updates from
  then on, the nonfree job's check grows a second kind of package, and
  machines read `[simurvan-nonfree]` that did not before.
- **B. Keep it ready, publish only if needed** (recommended): nothing
  changes for machines now; ADR 0073 holds 7.4 back on `wl` machines if
  7.4 reaches the snapshot before Arch's fix; this workflow says the day
  Arch's package builds on 7.4 (its job turns red with that message), and
  if Arch is still without it when the snapshot takes 7.4, A is done then,
  from a recipe that has been tested all along.

## Consequences

- One more recipe and one more workflow (two jobs, about 15 minutes, only
  on pull requests that touch what they test). Nothing published, nothing
  installed, nothing a machine runs changes.
- `wl` is built here, never loaded: no Broadcom card was tested, as
  before (ADR 0068). On 7.4 the module is built against a prepared source
  tree, not a built kernel, so modpost cannot check the symbols `wl.ko`
  needs against a `Module.symvers`; the job lists them and those it did not
  find exported by name.
- The recipe follows Arch's: when Arch moves `broadcom-wl-dkms`, this
  recipe is moved by hand (or dropped, if Arch carries 024).

## Rollback

Delete `packaging/broadcom-wl-dkms`, the workflow, the two tests and
`build-packages.sh`'s option. Nothing else depends on them.
