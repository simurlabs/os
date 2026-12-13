# The repository signing key

pacman trusts the Simurvan repository only with `SigLevel = Required
DatabaseRequired`: every package and the database must carry a valid
signature from the key in `simurvan-keyring`. When that key expires, pacman
refuses the repository and **no update installs on any machine**, Arch's
included. So the key is watched, and extended long before.

| | |
|---|---|
| Key | `FEC6E0257688FDFC46736FAA83138652895DEFF6` (ed25519; its user ID still reads "callssh OS packages", from before the rename: the fingerprint is what pacman checks) |
| Expires | 2028-11-27 |
| Secret half | with Saman (offline backup); CI holds it only as the `REPO_SIGNING_SUBKEY` secret of the `testing` and `stable` environments and the `RELEASE_SIGNING_SUBKEY` secret of `release` (ADR 0144), nowhere else |
| Public half | `packaging/simurvan-keyring/simurvan.asc`, shipped by `simurvan-keyring` |
| Watched by | `.github/workflows/key-expiry.yml` (weekly; fails 90 days before expiry) and `simurvan doctor` (`repo-key`: warns 90 days before, fails after) |

## Extend the expiry (every time, at least 90 days before)

On the machine that holds the secret key (Termux works):

```sh
FPR=FEC6E0257688FDFC46736FAA83138652895DEFF6
gpg --quick-set-expire "$FPR" 2y
gpg --armor --export "$FPR"               # the new public key
gpg --armor --export-secret-subkeys "$FPR" # what CI gets: the signing subkey, the primary stubbed
```

1. Replace `packaging/simurvan-keyring/simurvan.asc` with the new public key
   (keep the BEGIN/END lines) and update the date in `packaging/repo.conf`
   and this file.
2. Bump `pkgver` in `packaging/simurvan-keyring/PKGBUILD` (the date).
3. Replace the `REPO_SIGNING_SUBKEY` secret of the `testing` and `stable`
   environments (and `RELEASE_SIGNING_SUBKEY` of `release` while it is the
   same key) with that export: gpg on CI refuses to sign with a key its own
   copy says has expired. A key with no signing subkey yet (today's) is
   exported whole, `--export-secret-keys`, and the import warns (ADR 0144).
4. Pull request; CI (`key-expiry.yml`) must pass. After merge the Packages
   workflow publishes the new keyring, and every machine picks it up with
   its next update, while the old date is still valid.

The fingerprint does not change, so nothing else does.

## Replace the key (compromise, or loss)

A new key needs a keyring that machines will accept: publish it while the
old key still signs.

1. Make the new key, add it to `simurvan.asc` next to the old one, list both
   in `simurvan-trusted` (the PKGBUILD) and set `REPO_KEY_FPR` to the new one.
2. Publish the keyring signed by the **old** key; wait until machines have
   it (a release cycle).
3. Then sign with the new key, and move the old fingerprint to
   `simurvan-revoked`.

If the old key is compromised, skip the wait: revoke it in a keyring signed
by the new key and tell users to install that keyring with `pacman -U` by
hand (`simurvan doctor` points there once the old key is refused).
