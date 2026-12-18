# ADR 0223: What leaves the base leaves every machine

- Status: proposed (2026-12-17)
- Builds on: ADR 0222 (every machine is the same machine: `base.txt`,
  `baseline.conf`, the `packages`, `units` and `configs` facts and the
  record `/var/lib/simurvan/baseline.json`), ADR 0029 (state as facts),
  ADR 0131 (a fact that cannot stop the boot never holds back an update),
  ADR 0210 (the Updates panel reads `simurvan update --dry-run --json`)

## Context

ADR 0222 brings what a fresh install has to every machine, but only one
way: a line added to the base set reaches every machine, a line taken out
of it reaches none. A package dropped from `base.txt`, a unit dropped from
`baseline.conf` or a shipped file no longer copied stays on every machine
installed before the change, forever, while a fresh install no longer has
it. The machines drift apart again, in the other direction.

Saman (2026-12-17): Simurvan must be ahead of other desktop systems and
fast. Taking something away is harder than adding it: the same name may
be something the person installed, something another package needs, or
something the person took back on purpose. Getting that wrong removes the
person's program; doing it slowly makes every update pay for it.

## Decision

1. **Only what Simurvan installed leaves.** The record gains
   `placed`: the base packages Simurvan installed itself. The installer
   writes every base package it installed there; the `packages` fact adds
   what it installs; an update's own transaction writes what it is about
   to install (`placing`) before it runs, and the record moves those that
   arrived into `placed` after the facts. A package found installed (by
   the person, before it joined the base set, or on a machine recorded
   before this ADR) is in `packages`, never in `placed`, and never
   leaves: `simurvan state` names it as kept ("not installed by
   Simurvan"). A package Simurvan installed that the person removed is
   taken out of `placed`: should they install it again, it is theirs.

2. **A dependency first, then `-Rsu`.** A package that left the base set
   and is in `placed` is first marked as a dependency (`pacman -D
   --asdeps`), as if Simurvan had never asked for it by name, and written
   down in the record as `demoted`. It is then removed with `pacman -Rsu`
   only when no installed package that stays needs it (by name or by what
   it provides, unless another staying package provides that too):
   `-u` removes only targets nothing needs, `-s` takes along only
   dependencies nothing else needs and never one installed explicitly.
   Never a cascade (`-c`), so nothing the person installed goes with it.
   A package still needed stays as a dependency, named as kept ("still
   needed by app: a dependency now, it leaves with it") and leaves with
   the last package that needs it, at a later update. A `demoted`
   package the person marks explicit again (`pacman -D --asexplicit`, or
   asked for by name) is theirs: taken out of `placed` and `demoted`, kept
   and said.

3. **A replacement is one transaction.** When a new base package takes
   the place of a leaving one (`pacman -Si` says it conflicts with it,
   with something it provides, or replaces it), the `packages` fact
   installs it in one transaction with `--ask=4`, which says yes to that
   conflict, so the old one leaves in the same transaction and there is
   never a moment with neither. It is done only when every installed
   package the new one conflicts with is leaving; a conflict with any
   other package is left to pacman to refuse, and said. Such a package is
   not put in the update's own `-Su` transaction (whose `--noconfirm`
   would refuse the conflict).

4. **Units and files: only as Simurvan left them.** A unit Simurvan
   enabled (the record's `enabled`) that `baseline.conf` no longer names
   is disabled when it is still enabled; a unit it masked is unmasked
   when it is still masked. One the person changed since (a unit
   Simurvan enabled and the person masked) is kept and said. A file
   Simurvan placed that the lines no longer name is removed only when its
   md5 is still the one Simurvan recorded; an edited copy is kept and
   named ("left the base set; edited on this machine, kept"). Units or
   files the person already took away are simply forgotten by the record.

5. **Inside the update, undone with it.** All of this is the `packages`,
   `units` and `configs` facts of ADR 0222, between the update's pre and
   post snapshots, under its health check, trial boot and undo. A removal
   that fails having changed nothing is skipped and tried again (ADR
   0131); one that removed anything before failing fails the update,
   which is undone. Each pacman step is written to the record as it is
   done, inside the root, so an undone update also undoes the record.

6. **Free when nothing changed.** The record keeps the hash of the base
   set the machine last settled on (`shipped`: the package list in any
   order and the lines). The same hash, with nothing waiting as a
   dependency, reads nothing and runs no pacman command; whether a
   package is explicit, what it depends on and what it provides are read
   from pacman's local database files, never by `pacman -Q` per package.
   `pacman -Si` is asked once, for all the missing packages together,
   only when a new base set both adds and drops. A fake-machine test
   holds the unchanged path to zero commands.

7. **Said before and after.** `simurvan update --dry-run` lists each
   package that leaves as `NAME (dropped)`, its JSON gives `"dropped":
   true`, and the Updates panel says "leaves: no longer part of every
   Simurvan system". `simurvan state` and doctor give the fact as
   differing while something is to leave, and as kept, with every name
   and why, for what left the base set and stays.

## Consequences

- A machine installed before this ADR (its record has no `placed`) loses
  no package when the base set drops one: Simurvan cannot tell its own
  from the person's, and a removal on a guess is worse than a package
  kept and named. Units and files it placed do leave (the record already
  says Simurvan set them). A machine installed by `installer/install.sh`
  on top of an existing system writes no record at install time, so the
  same holds there.
- A package removed and installed again by the person between two
  updates, while still in the base set, cannot be told from Simurvan's
  copy; it leaves with the base set like Simurvan's would.
- `--ask=4` says yes to every package conflict in that one transaction,
  including one a dependency of the new package brings; the check covers
  the new package's own conflicts.
- A unit moved from `baseline.conf` to another fact is disabled by this
  one first; such a move must name the unit in both until every machine
  has the new fact.

## Tests

`baseline` unit tests on the fake machine: a dropped package removed,
one found installed kept, one another package needs marked as a
dependency and kept until that package goes, one marked explicit again
kept, a replacement in one transaction, the dry run's `(dropped)`, no
command at all when nothing changed (and none when the set changed but
nothing left), a removal that changed the system failing the update, one
that changed nothing skipped and done at the next update, units and files
that left removed or, edited, kept; a record from before this ADR reads.
`tests/baseline_test.sh`: marked first, `-Rsu`, never a cascade, the
installer and the update's transaction recording what they placed, the
replacement's one transaction, the hash, the dry run, the JSON and the
panel. `tests/shell_updates_test.sh`: the panel's words from `dropped`.
