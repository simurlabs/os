# ADR 0391: The mirror leaves out a package it refuses as too large

- Status: proposed
- Date: 2026-12-31
- Cause: with the pinned recipes in `[simurvan]` (ADR 0388) testing serves
  `brave-browser-1.101.68-1-x86_64.pkg.tar.zst`. Codeberg answered its
  upload with 413 (a file over its per-file limit, or the owner's storage
  quota), `mirror-sync.sh` stopped, and every Packages publish and
  Promote's mirror job since have failed after GitHub was already
  published (Packages runs on 70a19a0e and 6f214dd9, Promote on
  6f214dd9).

## Decision

1. A **package file** the mirror refuses with 413 is left out with its
   signature (the signature never goes up alone), and the run goes on: the
   other packages and both databases are copied, files the database no
   longer names are removed, and the run ends with a `::warning::` naming
   each file left out and its size. The mirror's database is still checked
   to be GitHub's bytes.
2. Clients are unchanged: pacman's first Server is `REPO_URL` (GitHub) and
   the mirror comes after it, so a file the mirror lacks is read from
   GitHub, as any file is today.
3. A **database or signature** the mirror refuses still fails the run: the
   mirror must never serve a database without its pair.
4. A pair the mirror already holds with other bytes (the size check
   started a repair) that the mirror then refuses is deleted, so a client
   gets a 404 there and reads GitHub, never bytes that do not match the
   database. A package's signature is staged and swapped like the file,
   so a wrong signature is repaired, not left beside a staged copy.
5. The function that uploads returns 0 and names a refused file in a
   marker instead of failing, so errexit keeps holding inside it.

## Consequences

Where GitHub cannot be reached, a refused package cannot be installed from
the mirror; the warning makes that visible on every run. Asking Codeberg
for a larger quota or file limit is the owner's step, not CI's.

## Tests

`tests/mirror_sync_test.sh`, with a `too-large NAME` fault in the Forgejo
stand-in: the run succeeds, warns with the file's name, the mirror holds
neither the file nor its signature but holds the rest and GitHub's
database; the next run with room copies it; a refused database fails the
run.

## Also

`simurvan-status`'s exec tests watched the process they had left behind by
its pid alone; on a busy runner the pid was given to another process
within a second and the test saw the stopped process "alive" again (Tests,
host-1, on this PR's first head). They now watch the pid together with its
start time (`/proc/PID/stat` field 22), read while it ran.
