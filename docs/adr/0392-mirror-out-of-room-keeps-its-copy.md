# ADR 0392: A mirror out of room keeps its previous copy and warns

- Status: proposed
- Date: 2026-12-31
- Cause: after ADR 0391 the Packages run on f174adcb left Brave out as
  planned, then the mirror refused `bruno-4.4.0-1-x86_64.pkg.tar.zst.sig`,
  a few hundred bytes, with 413: the organization's storage quota on
  Codeberg is full, not a per-file limit. ADR 0391 failed the run on a
  refused signature or database, so every publish stayed red over a quota
  only the owner can raise (a request is filed).

## Decision

1. A package's **signature** the mirror refuses: the package goes too
   (never a file without its signature) and both are named in the run's
   `::warning::`, as a refused package is (ADR 0391).
2. A **database or its signature** the mirror refuses means it is out of
   room. Nothing is swapped and nothing deleted, so the mirror keeps
   serving its previous copy whole: that database, its signature and every
   file it names. All four database files (`simurvan.db`, `simurvan.files`
   and their signatures) are staged before any is swapped, so a refusal of
   the second pair never leaves this publish's database beside the last
   one's files list. What this run staged, and the packages it added under
   new names, are deleted again (they hold room and the kept database does
   not name them). On a channel's first copy the database files go up
   under their own names; out of room for a later one, those go too, so
   the new release holds nothing rather than a database whose packages
   are gone (clients read GitHub). The run prints a `::warning::` saying the mirror keeps
   its previous copy, behind GitHub, and goes on to the next channel
   without failing.
3. Clients are unchanged: GitHub (`REPO_URL`) is their first Server; the
   mirror, behind or not, is the fallback with a consistent signed copy.
4. Once the owner's quota has room, the next run brings the mirror in step
   by itself.

This replaces ADR 0391's point 3 (a refused database failed the run).

## Tests

`tests/mirror_sync_test.sh` (fail before: 98 passed, 7 failed; after
105/105): a refused package signature drops the package too and warns; a
refused database keeps the previous database and every file it names, no
staged file left, warning, exit 0; a refused database signature after the
database was staged deletes the staged database; the next run with room
brings the mirror in step; a refused `simurvan.files` after `simurvan.db`
keeps both previous and drops the package the run added.
