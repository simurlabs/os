# 0174. The release ISO is hosted on archive.org; its signature and checksum stay on GitHub

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Amends [0025](0025-trusted-medium-and-hardware-report.md) decision 2
  (where the signed ISO is published) and the ISO's place in
  [0144](0144-the-signing-keys-never-reach-build-code.md) decision 2 (the
  `release` environment gains a job and two secrets). Their bodies are not
  edited. For after v0.1.0-alpha.1, which ships the ISO on GitHub as before.

## Context

ISO's `publish` job attaches the ISO, its `.sha256` and its `.sig` to the
tag's GitHub release (ADR 0025). GitHub refuses a release file of 2 GiB or
more. The release-compression ISO was about 1944 MiB for v0.1.0-alpha.1,
inside `iso/build.sh`'s guard (2 GiB less a 64 MiB margin, ADR 0045), but a
pull request's fast ISO is already about 2.08 GiB, and every snapshot move
or new driver brings the release ISO closer to the limit. When it passes,
the release cannot be published at all; until then, the limit decides what
the ISO may carry.

The ISO's trust never came from GitHub: the installer and docs/INSTALL.md
check the `.sig` against the release key's fingerprint (ADR 0025, 0145),
so a copy from any host is as good as GitHub's once its signature checks.

## Decision

1. **The ISO is on archive.org.** A new job, ISO's `archive` (between
   `sign` and `publish`), uploads it with archive.org's S3-like API
   (`PUT https://s3.us.archive.org/<item>/<ISO name>`,
   `authorization: LOW <access>:<secret>`, `x-archive-auto-make-bucket: 1`,
   no derive, `Content-MD5`, mediatype `software`, collection
   `open_source_software`, licence GPL-3.0, a title, the GitHub release as
   source). The item is **`simurvan-<version>`**, the tag without its `v`
   (`v0.2.0` → `simurvan-0.2.0`), the file the ISO's own name, so its URL
   is `https://archive.org/download/simurvan-<version>/<ISO name>`, known
   before the upload.
2. **The keys are the `release` environment's.** `IA_ACCESS_KEY` and
   `IA_SECRET_KEY` are read by the `archive` job alone, which builds
   nothing, holds no signing key and only reads (`actions: read`). They
   reach curl in a header file only the run can read, are never printed,
   and a missing or malformed key stops the job before anything is sent.
   `tests/signing_isolation_test.sh` refuses either key in any other job
   or environment.
3. **Signature and checksum stay on GitHub.** `publish` attaches
   `<ISO>.sha256`, `<ISO>.sig` and `<ISO>.download.md` (the archive.org
   link, size and SHA-256), never the ISO, and the release notes link the
   archive.org ISO and say to check it with the `.sha256` and `.sig` from
   GitHub. The ISO is not also put on GitHub when it would fit: one place
   for the ISO keeps the docs, the notes and the checks simple.
4. **No release without the ISO, and nothing replaced.** `release-iso.sh
   archive` verifies the ISO against the release key, tries the upload up
   to 5 times (30 s before the second, doubling, at most 10 min), stops at
   once on a refusal (403: wrong keys, or an item another account holds),
   then requires archive.org's metadata to list the file with the ISO's
   size, MD5 and SHA-1 (within an hour) and its download to have the ISO's
   size and SHA-256. Any failure fails the job, and `publish`, which needs
   it, does not run; `publish` itself checks archive.org's listing and the
   download's size again, without keys, before it makes the release. A run
   again leaves a file already there with the same bytes as it is, and
   stops on one with other bytes (as for GitHub assets).
5. **Integrity comes from the signature, not the host.** Neither GitHub
   nor archive.org is trusted for the ISO's bytes; the `.sig` by the release
   key is.

## Alternatives

- **The `internetarchive` Python CLI.** It does the same upload, but adds a
  dependency installed into a job holding the keys, and its retries and
  checks would still need wrapping to fail as decision 4 says; curl is
  already in every job and in `release-iso.sh`.
- **Uploading from the `sign` job.** One reviewer approval and one 2 GiB
  download fewer, but the release signing key and the archive.org keys
  would share a job; ADR 0144 keeps each key in the least code.
- **Splitting the ISO into parts under 2 GiB on GitHub.** Users would have
  to join them before checking, and every guide and tool that takes an ISO
  link would break.

## Consequences

- A release waits for a third approval of the `release` environment (the
  `archive` job), and its run takes longer: the upload, archive.org's
  processing (minutes, at times an hour) and a download that checks it.
  Should archive.org take longer, the job fails and is run again.
- The item name is first come, first served on archive.org: if another
  account took `simurvan-<version>`, the upload is refused (403) and no
  release is made; the item scheme then needs a new ADR. A copy someone
  else put there would still fail the `.sig` check.
- `iso/build.sh`'s size guard (ADR 0045) is unchanged: it still fails a
  release ISO over 2 GiB less 64 MiB. It now guards the driver cache's
  growth rather than a host's limit; raising it is a decision of its own.
- Releases before this ADR keep their ISO on GitHub; docs/INSTALL.md says
  both.

## Amendment (2026-12-18): the size guard

The consequence above ("`iso/build.sh`'s size guard is unchanged ...
raising it is a decision of its own") was decided: a release ISO is now
held to an 8 GiB safety cap, with no margin, and the 2 GiB rule is gone
from the build (ADR 0045, amendment of 2026-12-18). The publish path was
checked again: `publish` (`packaging/release-iso.sh`) uploads only the
`.download.md`, `.sha256` and `.sig`, never the ISO.
