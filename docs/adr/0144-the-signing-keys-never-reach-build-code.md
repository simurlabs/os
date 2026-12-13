# 0144. The signing keys never reach build code

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Builds on: [0004](0004-own-package-repo.md), [0013](0013-stable-channel-by-promotion.md),
  [0025](0025-trusted-medium-and-hardware-report.md), [0043](0043-simurvan-nonfree.md),
  [0068](0068-every-machine-gets-its-hardwares-workaround.md). Edits none.
- Audit SH-3 (fixed for the package repository; the release medium's key is
  gated, not yet separated: decision 4).

## Context

The package repository's signing key (`REPO_KEY_FPR`) was one repository
secret, `PKG_SIGNING_KEY`, imported into gpg *before* the build in
Packages' `publish` and `nonfree` jobs and in Packages (aarch64)'s
`build`. Those builds run pacman, makepkg of upstream sources, cargo and
everything they download, in the same job, so any of that code could read
the secret key from the keyring and sign whatever it liked as Simurvan.
The ISO workflow exported the same secret key to a file and ran
`iso/build.sh` in a privileged container with it, and then signed the ISO
in that job. Promote and aarch64 publish held it too. No workflow used an
environment, so any job of any branch's workflow file could name the
secret. And the secret was the whole key: whoever had it could also
certify, extend or add subkeys.

The Packages workflow's hardware kernels already did it the right way:
built in a job with no key, uploaded as an artifact, signed and published
by a job that builds nothing.

## Decision

1. **Build, then sign, in two jobs.** Every job that builds (pacman's
   build tools, makepkg, cargo, `build-packages.sh`, `build-aarch64.sh`)
   holds no signing secret, reads the repository (`contents: read`) and
   hands its packages to the next job as an artifact kept 3 days. The job
   that signs downloads the artifact, imports the key, runs
   `publish-github.sh` (which signs) and the mirror step, and runs no
   build code. Packages: `build` → `publish`, `nonfree-build` →
   `nonfree` (which checks the set again on the files it signs),
   `hardware-kernels-build` → `hardware-kernels-publish` (as before).
   Packages (aarch64): `build` (pull requests too) → `publish` (main only,
   not privileged). The `packages-publish` group and its queue stay on the
   publish jobs only; `[simurvan]`'s builds queue in a group of their own,
   `packages-build`, so their publishes join the publish group in commit
   order, as when the build ran inside the lock.
2. **Environments.** A signing secret is a secret of an environment, and
   only a job in that environment can read it:

   | Environment | Branches and tags | Required reviewer | Secret | Jobs |
   | --- | --- | --- | --- | --- |
   | `testing` | `main` only | none | `REPO_SIGNING_SUBKEY` | Packages `publish`, `nonfree`, `hardware-kernels-publish`; Packages (aarch64) `publish`; aarch64 publish `publish` |
   | `stable` | `main` only | `itscallssh` | `REPO_SIGNING_SUBKEY` | Promote `reconcile` |
   | `release` | `v*` tags only | `itscallssh` | `RELEASE_SIGNING_SUBKEY` | ISO `release-build`, `sign` |

   aarch64 publish fetches the files `aarch64.lock` names, holds each to
   its SHA-256 and signs them into databases: no package's code runs
   there, so it stays one job.
3. **Subkeys only.** Each secret is `gpg --armor --export-secret-subkeys
   FPR`: the signing subkey's secret, the primary's stubbed. It signs (gpg
   given the primary's fingerprint picks the signing subkey; every
   verifier here, `release-iso.sh`, `repo-audit.sh` and pacman, takes the
   primary fingerprint from VALIDSIG) but cannot certify, extend the key
   or make subkeys. `packaging/import-signing-key.sh` takes it, holds the
   primary fingerprint to the one `repo.conf` names, refuses a key with no
   usable secret signing key, and warns when the secret holds the
   primary's secret. There is no fallback to another secret: a missing one
   fails the job, naming the secret and its environment.
4. **The release medium.** `iso/build.sh` signs the medium manifest in the
   middle of the build, between mkarchiso's two passes, so for a `v*` tag
   the privileged build job (`release-build`) still holds the release
   subkey (exported with `EXPORT_TO`: subkeys only, removed when the build
   ends). That is the one exception to decision 1, held to the `release`
   environment's tag rule and required reviewer. The ISO's `.sig` is made
   by `sign`, a job that builds nothing and runs in no container; the
   publish job holds no key. A build by hand (no tag) holds no key at all:
   the medium gets a throwaway key only that ISO trusts, as before.
   Follow-up: split `iso/build.sh` in two (build with no key, then sign
   the manifest and write the ISO in a job that builds nothing), which
   takes the key out of the privileged build.
5. **Fingerprints later.** The key in use today is a primary key alone,
   with no signing subkey. The new repository and release keys, their
   signing subkeys, `REPO_KEY_FPR` and a `RELEASE_KEY_FPR` come in a pull
   request of their own once the owner has made them. Until then the
   release environment's secret is the repository key's
   (`release-iso.sh` verifies the ISO against `REPO_KEY_FPR`).
6. Held by `tests/signing_isolation_test.sh`: no job that builds names a
   signing secret except `release-build`; every job that names one runs in
   the environment its secret belongs to; no workflow names
   `PKG_SIGNING_KEY`; and the import script's behaviour with a
   subkey-only, a whole, a wrong and a certify-only key.

## Consequences

- Build code (upstream sources, their build systems, what they download)
  no longer runs where the repository key is: SH-3 is fixed for
  `[simurvan]`, `[simurvan-nonfree]`, the hardware kernels, aarch64 and
  stable. The release medium build still holds the release subkey,
  behind a reviewer (decision 4).
- Before this merges, the owner creates the three environments with the
  rules above and stores the secrets in them (`REPO_SIGNING_SUBKEY` in
  `testing` and `stable`, `RELEASE_SIGNING_SUBKEY` in `release`). Until the
  new keys exist, each holds today's whole key (the import warns), and
  `PKG_SIGNING_KEY` can be deleted from the repository's secrets.
- A Promote reconcile and a release wait for the reviewer. Promote's runs
  share the `packages-publish` group at the workflow level, so a
  reconcile waiting for approval holds that group and testing's publishes
  queue behind it until it is approved or rejected.
- A release asks the reviewer twice (`release-build`, then `sign`).
- The packages cross jobs as artifacts: a few minutes more per publish.
  A build can still put what it likes in the packages it hands on, as
  before; what it can no longer do is read the key, sign anything else
  with it, or take it away.
