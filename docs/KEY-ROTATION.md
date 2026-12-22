# The signing keys

pacman trusts the Simurvan repository only with `SigLevel = Required
DatabaseRequired`: every package and the database must carry a valid
signature by a key `simurvan-keyring` trusts. pacman refuses a file with
**any** signature by a key it does not know or has disabled, even next to a
good one. When the signing key expires, or a machine does not have the key
that signed, no update installs on that machine. So the keys are watched,
renewed long before they expire, and changed only in the stages below
(ADR 0145, audit SH-5).

| | Repository key | Release key | Old repository key |
|---|---|---|---|
| Primary | `EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48` "Simurvan Repository" | `8D349A107C5C2F7E9AB34F84F48E38ABAE38252A` "Simurvan Release" | `FEC6E0257688FDFC46736FAA83138652895DEFF6` (user ID still "callssh OS packages") |
| What it is | ed25519, certify only, offline with Saman; expires 2031-12-12 | the same | ed25519, one primary that signs; expires 2028-11-27 |
| Signing subkey | `59F64F624227AACE358050D5AC4CA3E6D95D0AB8`, **expires 2028-12-12** | `0885A0DEFBD3BC2118147A84C3400D97027FC2E2`, **expires 2028-12-12** | none |
| Signs | packages and databases of every channel | the medium manifest and the ISO's `.sig` (ADR 0025); never a package | from ADR 0145 on, only the transition keyring |
| CI secret | `REPO_SIGNING_SUBKEY` of the `testing` and `stable` environments (`gpg --armor --export-secret-subkeys`) | `RELEASE_SIGNING_SUBKEY` of the `release` environment | `PKG_SIGNING_KEY` (the whole key; until the revocation stage), Key transition's `sign` job only |
| Public half | `packaging/simurvan-keyring/simurvan.asc` | `packaging/simurvan-keyring/release.asc` | `packaging/simurvan-keyring/simurvan.asc` |
| In pacman's keyring | yes | **no** | yes, until the revocation stage |
| `packaging/repo.conf` | `REPO_KEY_FPR`, `REPO_SUBKEY_FPR` | `RELEASE_PRIMARY_FPR`, `RELEASE_SUBKEY_FPR` (not `RELEASE_KEY_FPR`: that is `release-iso.sh`'s test hook) | `REPO_OLD_KEY_FPR` |

`REPO_TRUSTED_FPRS` lists every key the keyring trusts (`simurvan-trusted`),
`REPO_REVOKED_FPRS` every key it disables (`simurvan-revoked`);
`simurvan.asc` holds exactly those keys, and the keyring package refuses to
build otherwise. `REPO_KEY_STAGE` says where the move stands.

Watched by `.github/workflows/key-expiry.yml` (weekly, `tests/key_expiry_test.sh`:
fails 90 days before either signing subkey, or the old key while it is
trusted, expires) and `simurvan doctor` (`repo-key`: the keyring's
`simurvan.expires`, the earliest of the trusted keys' signing expiries;
warns 90 days before, fails after).

## The move to the new repository key (ADR 0145)

Machines installed before ADR 0145 trust `FEC6…DEFF6` alone. A database or
package signed by the new key, or by both keys, is refused there. So the
old key signs one thing more, the keyring that trusts both, and nothing
signs with the new key until machines have had it.

### Stage 1: `REPO_KEY_STAGE=transition` (done)

Done: Key transition's `sign` finished 2026-12-13 15:42 Tehran.

1. Settings (docs/ORGANIZATION.md): the `key-transition` environment
   (`main` only, reviewer `itscallssh`), `PKG_SIGNING_KEY` left a
   repository secret; `PKGS_TOKEN` is to move into `key-transition` too
   (audit RV-CI-3; until then it is a repository secret);
   `REPO_SIGNING_SUBKEY` in `testing` and `stable` =
   `gpg --armor --export-secret-subkeys EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48`;
   `RELEASE_SIGNING_SUBKEY` in `release` =
   `gpg --armor --export-secret-subkeys 8D349A107C5C2F7E9AB34F84F48E38ABAE38252A`.
2. Actions → **Key transition** → *Run workflow* on `main`, approve `sign`.
   `build` makes `simurvan-keyring` (20261213, trusting both keys) with no
   key. `sign` builds nothing: it holds the package to this checkout
   (`packaging/check-keyring-package.sh`), imports the old key and runs
   `packaging/key-transition.sh`: the keyring signed by the old key, stored
   in `candidates` for good, and added to each channel of
   `REPO_TRANSITION_CHANNELS` (`testing`, `testing-aarch64`, and `stable`
   as its lock's files with the keyring swapped), each database signed by
   the old key alone and read back. A second run publishes the copy in
   `candidates` again and changes nothing else.
3. Meanwhile publishing pauses: Packages and Packages (aarch64) build but
   do not publish, `[simurvan-nonfree]` and the hardware kernels are not
   built, Promote does not reconcile stable, and `import-signing-key.sh`
   refuses `REPO_SIGNING_SUBKEY`. aarch64 publish fails if `aarch64.lock`
   changes. ISO releases are not affected (the release key).
4. Promote's daily mirror job copies the channels to Codeberg.

Run Key transition soon after the merge: until it has, Packages' `audit`
job fails, since `testing` serves an older `simurvan-keyring` than the
recipe's.

### Stage 2: `REPO_KEY_STAGE=new` (now)

Done: the promote pull request with the 20261213 keyring (#290) was
merged 2026-12-20, and `REPO_KEY_STAGE=new` (#302) on 2026-12-21; CI
signs with the new key since. What follows is the record of how.

**Condition, all of:**

- Key transition's `sign` succeeded, its read-back step for every channel
  of `REPO_TRANSITION_CHANNELS` included;
- Promote's mirror job has run since (the Codeberg copies serve the same
  databases);
- every machine you look after shows `simurvan-keyring 20261213-1`
  (`pacman -Q simurvan-keyring`) and `pacman-key --list-keys
  EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48`;
- at least 7 days (a stable soak) since the transition was published
  (Key transition's `sign` finished 2026-12-13 15:42 Tehran, so not
  before 2026-12-20 15:42 Tehran);
- `packaging/channels/stable.lock` on `main` names `simurvan-keyring`
  20261213-1 or newer. Key transition gave stable the transition keyring
  but left the lock as it was; a lock cut before (2026-11-29's names
  20261128-1, which trusts only the old key) would make Promote's
  reconcile publish that old keyring beside a database signed by the new
  key, and every machine installed from stable would refuse its first
  update. Promote's reconcile refuses such a lock before it imports the
  key (`packaging/keyring-accepts.sh --holds`), and `publish-github.sh`
  refuses to publish any database the keyring it names, or the keyring
  the channel serves now, does not take (`KEEP_SIGS=1` included), so the
  mistake stops with an error; it does not fix the lock.

In this order:

1. Merge the promote pull request whose lock names the 20261213 keyring
   (branch `promote/2026-12-14`: Promote's cut pushed it, but Actions may
   not open pull requests, so open it by hand). Its soak runs until
   2026-12-21 23:00 Tehran: Promote reconciles stable only after that,
   with the new key.
2. Then, not before the soak above ends, a pull request sets
   `REPO_KEY_STAGE=new`.

From its merge on, CI signs with the new key: the next Packages run
publishes `[simurvan]` and its database signed by `EC50…BCA48`, and Key
transition refuses to run. Do not approve a `stable` reconcile whose
plan ran against a lock older than the 20261213 keyring (it fails anyway).

A machine that missed the transition stops at the database. It takes the
transition keyring by hand (signed by the old key, which it trusts), then
updates:

```sh
sudo pacman -U https://github.com/simurlabs/pkgs/releases/download/candidates/simurvan-keyring-20261213-1-any.pkg.tar.zst
```

An ISO built before ADR 0145 installs a machine that trusts the old key
only: make a release after the transition, so the ISO people download
carries the new keyring.

### Stage 3: revoke the old key (later; not done yet)

A keyring version that moves `FEC6…DEFF6` from `REPO_TRUSTED_FPRS` to
`REPO_REVOKED_FPRS`, signed by the new key, after which `PKG_SIGNING_KEY`
is used nowhere.

**Condition, all of:**

- `REPO_KEY_STAGE=new` for at least a release cycle, and the machines you
  look after have updated since;
- no channel serves a file only the old key signed that a machine still
  installs: for `testing`, `testing-aarch64` and `testing-nonfree`,
  `AUDIT_KEY_FPR=EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48 bash
  packaging/repo-audit.sh channel CHANNEL` passes (every database and
  package signed by the new key; a package whose only signature is the
  old key's gets a `pkgrel` bump so it is built and signed again);
  `stable` has been cut and reconciled from such a `testing`; the
  `aarch64.lock` names a base copy published after stage 2 (its databases
  signed by the new key);
- a release ISO made after stage 2 exists.

Then one pull request: `REPO_TRUSTED_FPRS="EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48"`,
`REPO_REVOKED_FPRS="FEC6E0257688FDFC46736FAA83138652895DEFF6"` (its public
half stays in `simurvan.asc`, so `pacman-key --populate` can disable it),
`pkgver` of the keyring bumped; `.github/workflows/key-transition.yml`,
`packaging/key-transition.sh`, `REPO_OLD_KEY_FPR`,
`REPO_TRANSITION_CHANNELS` and the `PKG_SIGNING_KEY` case of
`import-signing-key.sh` removed, with their tests. After its merge the
Packages run publishes the revoking keyring; delete `PKG_SIGNING_KEY` and
the `key-transition` environment.

## Renew a signing subkey (before 2028-12-12)

The subkeys expire on **2028-12-12**; `key-expiry.yml` fails from
2028-09-13. On the machine that holds the offline primary:

```sh
FPR=EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48   # the release key: 8D349A107C5C2F7E9AB34F84F48E38ABAE38252A
SUB=59F64F624227AACE358050D5AC4CA3E6D95D0AB8   # the release key: 0885A0DEFBD3BC2118147A84C3400D97027FC2E2
gpg --quick-set-expire "$FPR" 2y "$SUB"        # extend the signing subkey
gpg --armor --export-secret-subkeys "$SUB!"     # what CI gets: that subkey, the primary stubbed
```

1. Public halves: `gpg --armor --export $REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS
   >packaging/simurvan-keyring/simurvan.asc` (repository key) or `gpg --armor
   --export 8D349A107C5C2F7E9AB34F84F48E38ABAE38252A
   >packaging/simurvan-keyring/release.asc` (release key); update the dates in
   `packaging/repo.conf` and this file.
2. Repository key: bump `pkgver` in `packaging/simurvan-keyring/PKGBUILD`, so
   machines get the extended key.
3. Replace `REPO_SIGNING_SUBKEY` in `testing` and `stable` (or
   `RELEASE_SIGNING_SUBKEY` in `release`) with the export: gpg on CI
   refuses to sign with a key its own copy says has expired.
4. Pull request; `key-expiry.yml` and CI must pass. The Packages run after
   the merge publishes the keyring, while the old date still holds.

`import-signing-key.sh` refuses a secret whose usable signing key is not the
one repo.conf names. The primaries expire on 2031-12-12: extend them
the same way (`gpg --quick-set-expire "$FPR" 5y`) well before.

## Replace a signing subkey (two steps)

Extending a subkey's expiry ships in one step: the machines already hold
the subkey, and the old date still holds while the keyring that extends
it goes out. A **new** repository signing subkey cannot. A machine holds
only the public subkeys its installed `simurvan-keyring` shipped; a
database signed by a subkey it does not hold is refused (`NO_PUBKEY`)
before pacman can install the keyring that would bring it, so every
machine stops updating. Ship the public half first, switch the secret
later:

1. **Publish the new subkey's public half, still signing with the old
   one.** On the machine with the offline primary:
   `gpg --quick-add-key EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48 ed25519 sign 2y`.
   A pull request exports the public keys again into
   `packaging/simurvan-keyring/simurvan.asc` (now with both subkeys) and
   bumps the keyring's `pkgver`; `REPO_SUBKEY_FPR` and the
   `REPO_SIGNING_SUBKEY` secrets stay as they are. Its merge publishes
   the keyring to `testing`, signed by the old subkey, which every machine
   trusts. Cut and promote it to stable as usual (Promote).
2. **Wait** until the machines have it: the keyring has been on `testing`
   and on stable (its lock merged and reconciled) for at least a stable
   soak (7 days), and every machine you look after shows the new
   keyring's version (`pacman -Q simurvan-keyring`) and the new subkey
   (`sudo gpg --homedir /etc/pacman.d/gnupg --list-keys --with-subkey-fingerprints
   EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48`).
3. **Switch.** A pull request sets `REPO_SUBKEY_FPR` to the new subkey;
   replace `REPO_SIGNING_SUBKEY` in `testing` and `stable` with
   `gpg --armor --export-secret-subkeys "NEWSUB!"` (that subkey alone)
   when it merges. From then on CI signs with the new subkey. Retire the
   old one later, in a further keyring (revoke it with `revkey`), once
   nothing still served is signed by it alone.

The publish enforces the order: `publish-github.sh` refuses, before
anything is uploaded, a database or package signed by a subkey the
keyring the channel serves now does not hold, and one the keyring the new
database names would not take (`packaging/keyring-accepts.sh`; a test in
`tests/publish_github_test.sh` switches in one step and is refused, then
in two and goes through). So switching the secret early stops the
publish with that message; it does not reach machines. The release key's
subkey is not checked by pacman: replace it in one step (its public half
in `release.asc`, `RELEASE_SUBKEY_FPR`, the `RELEASE_SIGNING_SUBKEY`
secret).

## A key is compromised

- **A signing subkey:** add a new one and replace it in the two steps
  above, with the wait as short as the machines you look after allow (a
  keyring revoking the subkey that still signs would make the publish
  refuse its own database). Then revoke the old subkey with the primary
  (`gpg --edit-key FPR`, `key N`, `revkey`) in a further keyring, signed
  by the new subkey; the revocation travels with the key, and machines
  that take that keyring refuse the revoked subkey's signatures.
- **A primary, or the old key:** skip the waits. Revoke it in a keyring
  (`REPO_REVOKED_FPRS`) signed by the key that remains, publish, and tell
  users to install that keyring with `pacman -U` by hand (`simurvan doctor`
  points there once the old key is refused).
