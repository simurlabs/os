# 0146. The medium check is an integrity check, and it names the release key

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0025](0025-trusted-medium-and-hardware-report.md) decision 1
  (what the check proves, and how its verdict is worded) and its
  consequence "People can prove an ISO is Simurvan's before they write
  it", which holds only for the ISO's `.sig` checked out of band. Builds on
  [0069](0069-the-summary-replaces-the-typed-disk-path.md) (technical lines in the
  log), [0144](0144-the-signing-keys-never-reach-build-code.md),
  [0145](0145-the-repository-key-moves-in-stages.md) (the release key).
  Edits none.
- Audit SH-6 (medium). Leaves SH-21 (authenticity at boot: Secure Boot,
  or Limine's enrolled config and hash chain) open.

## Context

ADR 0025 decision 1 says "the medium proves itself": the live system
checks every file of the stick against `simurvan/medium.sha256`, a
manifest signed "by the Simurvan release key". The key `gpgv` checks the
signature against is `/usr/local/share/simurvan/medium/key.gpg`, inside
the live root image the manifest covers, and `iso/build.sh` puts there the
public half of whichever key signed: the release signing subkey on a `v*`
tag (ADR 0144, 0145), a throwaway key made for that one ISO everywhere
else (pull requests, ISO E2E, builds by hand). Nothing compared the key
with the release key: the installer said "The USB stick is intact" for
either, and kept the fingerprint in the log.

So anyone who changes an ISO can write a new manifest, sign it with a key
of their own and put that key in `key.gpg`, and the check calls the
medium good. The check catches a damaged stick, never a rebuilt one, while
its words ("proves itself") said more, and a reader could take them as a
reason to skip the `gpg --verify` that `docs/INSTALL.md` asks for.

No check on the medium can settle this alone: the installer that checks is
itself on the medium, so whoever rebuilds the ISO can change it too. What
it can do is say plainly which key signed, by a fingerprint the installer
carries rather than one the medium's keyring supplies, so that a medium
signed by any other key is never mistaken for a release.

## Decision

1. **The release key is compiled in.** `simurvan-install-core` has
   `medium::RELEASE_PRIMARY_FPR`, the release key's primary fingerprint,
   all 40 digits (`8D349A107C5C2F7E9AB34F84F48E38ABAE38252A`).
   `packaging/repo.conf`'s `RELEASE_PRIMARY_FPR` stays the one place the
   build and publish scripts read; a unit test holds the constant to it
   and to the fingerprint `docs/INSTALL.md` gives, and `iso/build.sh`
   refuses a medium signed with the release key that its own installer
   does not call the release medium (and one signed with another key that
   it does not call another key's).
2. **Which key signed, from gpgv's status words alone.** The decision reads
   `gpgv --status-fd` and never its human text. Accepted: exactly one
   signature, one `GOODSIG` and one `VALIDSIG` whose signing key and
   primary key are whole fingerprints. It is the release key when
   `VALIDSIG`'s primary field (or, from an older gpgv without that field,
   the signing key itself) is exactly `RELEASE_PRIMARY_FPR`; never by a
   short or long key ID, a user ID, or a prefix. gpgv names a subkey's
   primary only through the binding signature it checked, so another
   key's subkey put under the release key's primary is no key to it
   (`NO_PUBKEY`). Refused, as `BADSIG` and `ERRSIG` already were: a
   signature by an expired or a revoked key (`EXPKEYSIG`, `REVKEYSIG`)
   and an expired signature (`EXPSIG`), for which gpgv exits 0, and more
   than one signature.
3. **Three outcomes, each its own.** The verdict `good` records
   `signer=release` or `signer=other` beside the key (in `/run/simurvan/medium`
   and the installed system's `/var/log/simurvan/medium.txt`; a record
   without it, or one that says release for another fingerprint, reads as
   `other`):
   - *release*: "The USB stick is intact and signed by Simurvan's release
     key" (a check mark); the log line names the key.
   - *other*: "The USB stick is intact, but not signed by Simurvan's
     release key" in amber on the first screen and again on *Summary*,
     where Enter begins the install; the log line names the key and says
     it is a development build or one someone else made. The install is
     allowed, as before: every pull request, ISO E2E and hand-made ISO is
     signed this way, and the check of the bytes is still worth having.
   - *bad*: a file not as built, or a signature refused by decision 2;
     nothing is written to any disk, as before.
   `simurvan.medium_check=off` stays *off*. The unattended install
   (`--answers`) prints the same verdict line before it begins.
4. **Worded as an integrity check.** The interface, the logs, ADR 0025's
   index row, `docs/INSTALL.md`, `docs/ISO.md`, `docs/FIRST-INSTALL.md` and
   the code say the medium is *checked*: intact, and which key signed it.
   That the ISO is Simurvan's is proved before it is written, by checking
   its `.sig` against the release key's fingerprint out of band, which
   `docs/INSTALL.md` asks for and now says is the only proof.

## Consequences

- A rebuilt ISO signed by its builder's key can no longer pass for a
  release: it shows *other*. A rebuilt ISO that also changes the
  installer can still show anything; that is the limit of a check that
  runs from the medium, and SH-21 (verified boot) is where it is closed.
- Every ISO that is not a `v*` tag's shows the amber line. ISO E2E checks
  it does (`signer=other`, live and on the installed system), so a
  development ISO can never be called a release by accident.
- A release ISO kept on a stick after its signing subkey expires
  (2028-12-12, unless renewed before it is built) is refused at the
  check: the key on the medium is the one it was built with, and gpgv
  says `EXPKEYSIG`. The message says to download a current ISO. A key
  renewed before the build is not affected.
- No option requires the release key for an unattended install: the code
  that would enforce it runs from the same medium, so it would add no
  proof; the verdict line says which key signed for whoever reads the log.
- No new key, secret or workflow; the release key's handling is ADR 0145's.

## Rollback

Drop the `signer` field and the amber line; the check of the bytes and
the signature stays as ADR 0025 has it. A record with `signer=` is still
read by the older parser (it ignores unknown lines).
