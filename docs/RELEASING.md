# Releasing

- Versioning: [SemVer](https://semver.org). Pre-1.0, minor bumps may break.
- Channels (ADR 0374): Edge (`testing`, every merge) → Release candidate
  (`rc`, a version named and cut from testing) → Stable (that candidate's
  files, released by merging its lock).

## Checklist
1. CI and ISO E2E (release compression) green on `main`.
2. Move *Unreleased* in `CHANGELOG.md` to the new version with the date.
3. Bump `version` in the root `Cargo.toml` and `VERSION` in `installer/install.sh`.
4. Tag `vX.Y.Z`, signed: `git tag -s vX.Y.Z -m "vX.Y.Z"`.
5. Publish packages to `testing`; promote to `stable` after the soak period.

## The release ISO (ADR 0025, 0037)

Pushing the tag builds and signs the ISO, puts it on archive.org and
attaches its `.sha256`, `.sig` and `.download.md` to the release (Actions →
ISO, ADR 0174); the release build, the signing job and the archive job
each wait for the `release` environment's reviewer (ADR 0144). The archive
job's item is `simurvan-X.Y.Z` (tag `vX.Y.Z`); it needs `IA_ACCESS_KEY` and
`IA_SECRET_KEY` in `release`, and the release is not published unless the
ISO is on archive.org with its bytes. A failed run is run again: what is
already there with the same bytes is kept. It is
always built with the release compression: the live root in xz, the system
image in `zstd -19`, under the 8 GiB safety cap `iso/build.sh` keeps
against a build that ran away (ADR 0045, amended 2026-12-18; GitHub's
2 GiB limit for a release file no longer applies to the ISO, which is on
archive.org).

- Pull request checks build a *fast* ISO (zstd throughout): larger, built
  in seconds, never released. `iso/build.sh` refuses fast with a signing
  key or on a tag, and `packaging/release-iso.sh` signs and publishes only
  an ISO whose `simurvan/build-profile` (covered by its signed manifest)
  says `compression=release`. To see what an ISO is:
  `bsdtar -xOf simurvan-*.iso simurvan/build-profile`.
- Before tagging, the ISO E2E run on the commit to release must be green:
  it runs on every merge to main with the release compression (or run it by
  hand: Actions → ISO E2E → Run workflow). Its summary gives the ISO's size;
  the build log gives its room under the 8 GiB cap.
- A local build is release unless you ask: `SIMURVAN_ISO_COMPRESSION=fast
  sudo iso/build.sh` for a quick one you will not publish.

## Moving the Arch snapshot (ADR 0012)

Mondays (or Actions → Move snapshot → Run, with a day) the Move snapshot
workflow does steps 1 and 2 below (the hardware coverage data included), writes the aarch64 lock for the same day
(`aarch64-snapshot.sh lock`, ADR 0017) and pushes a `snapshot/<day>` branch;
open its draft pull request by hand if Actions may not. What the job's
token pushes starts no workflow, so the job then starts, by
workflow_dispatch on the branch, every check a pull request of it would
get (`packaging/dispatch-checks.sh`, audit SH-13); they show on the pull
request's commit. Promote's cut does the same for its `promote/<day>`
branch. The aarch64 copy
must move at least every 45 days (`simurvan doctor`, `arch-snapshot`).
After the merge, aarch64-publish publishes the new day's copy; then run E2E
on main by hand once (Actions → E2E → Run workflow): in the pull request the
day was not published yet, so its check against the published databases
was skipped.

1. Pick the day: the newest complete one in https://archive.archlinux.org/repos/
   (yesterday, UTC).
2. Change `SNAPSHOT` in `packaging/snapshot.conf`, and `pkgver` (the same
   date with dots) with `pkgrel=1` in `packaging/simurvan-snapshot/PKGBUILD`,
   in a pull request; the build refuses the two disagreeing. If the new
   day has another Qt (`qt6-base`), raise `pkgrel` in
   `packaging/quickshell/PKGBUILD` too (ADR 0015). If Arch rebuilt
   `hyprland` (a new pkgrel), `packaging/hyprland/PKGBUILD` takes
   `pkgrel=<Arch's>.1`; if the day has another Hyprland version, move
   `packaging/hyprland` to it first (source, checksum, the patch checked by
   `tests/hyprland_patch_test.sh`; ADR 0038). `packaging/move-snapshot.sh`
   does the pkgrels and stops at a new Hyprland. Then run
   `packaging/hardware-coverage.sh` (ADR 0044; the workflow does): it reads
   the new day's `linux` into `packaging/hardware-coverage/linux.tsv`, and
   the coverage test fails until every new driver, id or firmware part has
   a row of the hardware table or a decision in
   `packaging/hardware-coverage/coverage.toml`. CI and
   the ISO end-to-end test install and update from that day; only a green
   run is merged.
3. After the merge the Packages workflow publishes `simurvan-snapshot` with
   the new date to testing; stable gets it by promotion (below).

A security fix that cannot wait for the weekly move: the same steps, now.

The workflows' containers (`archlinux` and the arm64 jobs' image) run at an image digest,
written `name:<dated tag>@sha256:<index digest>` (audit SH-16): a rebuilt
`latest` changes nothing until a pull request moves the pin, and the dated
tag says how old it is. Dependabot does not read workflow `container:`
lines, so move it by hand when the image is older than the snapshot day:
`docker buildx imagetools inspect archlinux:base` gives the index digest
(the `Digest:` line; the dated tag with the same digest is on Docker Hub),
the same for `debian:trixie`; replace it in every workflow at once
(`tests/repo_audit_test.sh` refuses two digests of one image).

A package version, once published, never changes: Packages refuses to
publish a rebuild of a published version that installs anything different.
Changing what a package installs means bumping its `pkgrel` (or `pkgver`).

## Release candidates and releases (ADR 0013, 0375)

Three channels (ADR 0374): Edge is the `testing` release, which every merge
to main reaches; Release candidate (`rc`) serves exactly the files
`packaging/channels/rc.lock` names; Stable those `packaging/channels/stable.lock`
names. Nothing is built for rc or stable, nothing is cut on a schedule, and
nothing waits out a soak.

1. **Name the version.** Set `Cargo.toml`'s version to the candidate's
   (`0.2.0-rc.1`; the last candidate of a release is `0.2.0`) in a pull
   request, and let it reach testing (the Packages workflow).
2. **Cut the candidate.** Actions → Promote → Run, action *candidate*,
   version `0.2.0-rc.1`. It copies testing's packages and signatures into
   the `candidates` release and opens a pull request with the new
   `rc.lock`. Its checks hold the files to candidates, unchanged and signed,
   the simurvan package to the version, and no version older than the
   candidate before.
3. **Merge it.** rc serves the candidate at once: the reconcile job, after
   the stable environment's reviewer approves the run (ADR 0144), publishes
   exactly the locked files to `rc`, then the mirror.
4. **Release.** Actions → Promote → Run, action *release*: a pull request
   whose `stable.lock` is the current candidate's files, unchanged. Merging
   it is the release; stable serves those files once the run is approved.

The daily run only reconciles (a missed publish heals) and mirrors.
Rolling a channel back: revert its lock commit and add `rollback=yes` to the
lock in the revert pull request; the reconciler publishes the previous set.
