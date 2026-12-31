# ADR 0387: Apps from the recipes repository: one catalog, one publisher

- Status: proposed
- Date: 2026-12-31
- Builds on: ADR 0234 (Install in the menu), ADR 0365 (Games), ADR 0366 (AI and the vendor lane), ADR 0383 (release branches)
- Changes, one pull request each, in this order: see "Steps"

## Context

The menu's Install section already does the hard part. `apps.json`
(shipped inside the signed `simurvan` package) is the catalog: sections,
tabs, marks, one line each, packages, arches, needs. `simurvan apps add`
installs through `simurvan update --add` (lock, snapshot pair, health
check, undo), `remove` never takes the base set or a package another app
uses, and the vendor lane (ADR 0366) makes a pinned, checksummed vendor
file a pacman package on the machine for licences that forbid passing it
on. The menu only shows the list and runs the command.

The gap is the recipes repository (simurlabs/pkgs). It builds and tests
32 recipes (browsers such as Brave, Zen and Helium, AI tools such as
Goose, Cline, Kilo Code and Continue, emulators, Vesktop, Voxtype,
LocalSend, Sunshine...), but:

- its own publisher has never run (its signing environment is not set
  up), so none of them reaches a machine;
- were it set up, it would publish a second repository
  (`[simurvan-pkgs]`) with a second key, a second channel model beside
  ADR 0383's, and a second section in every pacman.conf;
- only one of its packages (`heroic-games-launcher`) is in `apps.json`,
  and nothing checks the two lists against each other.

A first sketch proposed a separate `catalog.json` in pkgs. That would be
a second catalog of the same apps beside `apps.json`, a second file to
sign, and a second place for the menu to read: more moving parts for the
same result.

## Decision

1. **One catalog: `apps.json`.** An app whose packages come from the
   recipes repository is an ordinary entry; its packages are named like
   Arch's. The UI fields (section, tab, mark, about) stay where the
   menu's other apps keep theirs. No second catalog file.

2. **One repository, one publisher: `[simurvan]`.** The recipes
   repository builds and tests; it does not publish. This repository's
   publish workflow, the one that already signs `[simurvan]` and runs the
   channel model of ADR 0383, takes the recipes' packages from a pinned
   recipes commit and signs them into the same channels as `simurvan`
   itself: testing from main, rc from a release branch, stable as rc's
   bytes. Machines get no new section, no new key, no new channel.

3. **The pin is one line of `packaging/repo.conf`** (`PKGS_COMMIT`), moved
   forward by a pull request like any change, so ISO E2E and the tests
   judge the exact set of packages a channel will serve, and a release
   branch keeps the recipes it was cut with. The publish takes that
   commit's tested build artifacts and checks each package's `.BUILDINFO`
   names that commit; a missing or mismatched one fails the publish, it
   is never rebuilt or taken from elsewhere.

4. **Checked both ways, in CI.** Every `apps.json` package is on the Arch
   snapshot, a recipe of `packaging/`, or a recipe of the pinned recipes
   commit, for every arch the app is offered on. Every recipe of the
   pinned commit is either named by an app or listed in the recipes
   repository as not an app (a library, a dependency, a hardware tool),
   so a new recipe cannot be built and then forgotten.

5. **Licences that need a yes.** The vendor lane and `[simurvan-nonfree]`
   stay as they are (never hosted; NVIDIA only). An app whose licence
   asks the person to accept terms carries the terms' text and link in
   its entry; `simurvan apps add` refuses it until the person accepted
   that text, and records the acceptance (app, text checksum, time) under
   `/var/lib/simurvan/`; the menu shows the text before the button.

6. **Logic stays in Rust.** Listing, sizes, add, remove, licence
   acceptance: `simurvan apps`. The menu shows and sends.

## Steps (one pull request each, failing test first)

1. `PKGS_COMMIT` in `repo.conf` and the publish taking the pinned
   recipes' packages into `[simurvan]` testing (this repository), with
   the recipes repository's publisher retired (pkgs).
2. The CI cross-check of decision 4 (both repositories). The recipes
   that are apps but have no entry yet are listed as waiting, in the same
   list as the recipes that are not apps; the check fails when a recipe
   is added to the waiting list, so it only shrinks and no new recipe can
   join it.
3. Recipe apps into `apps.json`, section by section, each with its mark,
   each taking its recipe off the waiting list; real menu renders to
   Saman before the first. The step ends with the waiting list empty.
4. Licence acceptance (decision 5).

Outside this ADR, in the recipes repository: build only changed recipes
and what depends on them (no raised time limit), and aarch64 as a column
of the same build after x86_64 is stable.

## Consequences

- One catalog, one repository, one key, one channel model: a recipe app
  follows `simurvan` through testing, rc and stable with no extra rule.
- Adding an app is two reviewed changes: the recipe, then its entry and
  the pin.
- The recipes repository's publish workflow and its `pkgs-testing` and
  `pkgs-stable` releases are no longer needed.

## Not decided here

- Session Desktop's bundled GeoLite2 database: it ships only if its
  licence text allows redistribution, read first; otherwise the recipe
  removes it, with a test.
