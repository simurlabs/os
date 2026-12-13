# 0145. The repository key moves in stages

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0144](0144-the-signing-keys-never-reach-build-code.md)
  decision 5 (the fingerprints, and the old key's one last use) and its
  consequence that `PKG_SIGNING_KEY` can be deleted. Builds on
  [0004](0004-own-package-repo.md), [0013](0013-stable-channel-by-promotion.md),
  [0025](0025-trusted-medium-and-hardware-report.md). Edits none.
- Audit SH-5 (medium).

## Context

Everything took exactly one key: `REPO_KEY_FPR` was at once the key CI
signed with and the only key machines trusted, the keyring package
exported that key alone and wrote an empty `simurvan-revoked`, and
`release-iso.sh` wanted "exactly one key, that one". The documented
rotation ("set `REPO_KEY_FPR` to the new one … publish the keyring signed
by the old key") could not be done: its first step dropped the old key
from the keyring and began signing with the new one in the same publish.

ADR 0144 moved CI to signing subkeys in environments, but the key in use
(`FEC6E0257688FDFC46736FAA83138652895DEFF6`) is a primary with no subkeys,
held whole in the repository secret `PKG_SIGNING_KEY`, which cannot be
exported again. Saman has made two new keys, each an offline primary that
only certifies with a signing subkey for CI: the repository key
`EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48` (subkey
`59F64F624227AACE358050D5AC4CA3E6D95D0AB8`) and the release key
`8D349A107C5C2F7E9AB34F84F48E38ABAE38252A` (subkey
`0885A0DEFBD3BC2118147A84C3400D97027FC2E2`); primaries expire
2031-12-12, subkeys 2028-12-12.

Every machine installed so far trusts the old key alone, and pacman
refuses a database or package with any signature by a key it does not
know, even beside a good one (libalpm, `_alpm_check_pgp_helper`). So
neither the new key nor a double signature can sign anything such a
machine must read until it has the new key, and only the old key can
bring it there.

## Decision

1. **Lists, not one key.** `packaging/repo.conf` names
   `REPO_TRUSTED_FPRS` (what `simurvan-trusted` lists), `REPO_REVOKED_FPRS`
   (what `simurvan-revoked` lists; their keys are shipped too, so
   `pacman-key --populate` disables them), `REPO_KEY_FPR` and
   `REPO_SUBKEY_FPR` (what CI signs with), `REPO_OLD_KEY_FPR`, and the
   release key apart: `RELEASE_PRIMARY_FPR`, `RELEASE_SUBKEY_FPR`, public
   half `packaging/simurvan-keyring/release.asc`, not in the pacman
   keyring. Not `RELEASE_KEY_FPR`, which `release-iso.sh` reads as its
   test hook. `simurvan.asc` must hold exactly the trusted and revoked
   keys, or the keyring does not build. `simurvan.expires` is the
   earliest of the trusted keys' signing expiries.
2. **Stages.** `REPO_KEY_STAGE` is `transition` or `new`, set by hand in
   a pull request:
   - `transition`: nothing signs with the new key. `import-signing-key.sh`
     refuses `REPO_SIGNING_SUBKEY`; Packages and Packages (aarch64) build
     but skip their publish jobs, the nonfree and hardware-kernel plans
     build nothing, Promote does not reconcile. Key transition may run.
   - `new`: CI signs with `REPO_KEY_FPR`; Key transition and
     `PKG_SIGNING_KEY` are refused.
3. **One transition job.** `.github/workflows/key-transition.yml`, by hand
   on `main`: `build` makes `simurvan-keyring` with no key (a 3-day
   artifact); `sign`, in the `key-transition` environment and the
   `packages-publish` group, builds nothing. It holds the package to the
   checkout (`check-keyring-package.sh`: name, version, files, install
   script, trusted and revoked lists, keys packet for packet), imports
   `PKG_SIGNING_KEY` (the one place any workflow names it) and runs
   `key-transition.sh`: the keyring signed by the old key, stored in
   `candidates`, added to each channel of `REPO_TRANSITION_CHANNELS`
   (`testing`, `testing-aarch64`; `stable` as exactly its lock's files
   with the keyring swapped), each database signed by the old key alone,
   then read back. A run again reuses the copy in `candidates`, so every
   channel serves the same bytes.
4. **Revocation later.** A later keyring version moves the old key to
   `REPO_REVOKED_FPRS`, signed by the new key, once the condition in
   `docs/KEY-ROTATION.md` holds (every served file a machine installs is
   signed by the new key, stable re-cut, a new ISO out); then the
   transition job, `REPO_OLD_KEY_FPR` and `PKG_SIGNING_KEY` go.
5. **The release key verifies releases.** `release-iso.sh` checks the
   ISO's `.sig` and medium manifest against the release key;
   `import-signing-key.sh` holds each secret to its primary and to the one
   signing key repo.conf names for it.
6. Held by `tests/key_rotation_test.sh` (the committed keys against
   repo.conf; the keyring's lists; the package check; a whole rotation
   with test keys under pacman's rule), `tests/signing_isolation_test.sh`
   (`PKG_SIGNING_KEY` in Key transition's `sign` only; the gates) and
   `tests/key_expiry_test.sh` (both subkeys and, while trusted, the old
   key).

## Consequences

- From merge to `REPO_KEY_STAGE=new`, nothing new reaches any channel
  but the transition keyring. The pause lasts as long as the owner
  waits for machines to update (at least a stable soak).
- A machine that did not update during the pause takes the transition
  keyring by hand with `pacman -U` from `candidates`; an ISO made before
  this needs that too, so a release follows the transition.
- `PKG_SIGNING_KEY` stays until the revocation stage; it should be an
  environment secret of `key-transition`, not a repository secret, which
  any workflow could read.
- Until revocation, files the old key signed stay valid, and a stolen old
  key still signs packages machines accept: the reason to reach stage 3.
