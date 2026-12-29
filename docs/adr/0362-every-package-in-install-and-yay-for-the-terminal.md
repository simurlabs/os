# ADR 0362: Every package in Install, from an index the pacman hook keeps; yay for the terminal

- Status: proposed (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0258 (any package from the Install tab), ADR 0312 (the menu starts no program on open), ADR 0240 (multilib on x86_64), ADR 0236 (own packages wired from the medium), ADR 0324 (programs on the medium)
- Changes: `simurvan apps index` (reads the synced databases itself, `--system`), `simurvan apps multilib on` (new), the pacman hook `93-simurvan-packages-index`, the Install page's Packages section, `packaging/yay/PKGBUILD` (new own package)

## Context

Saman's list of 2026-12-29, item 1, and the Install rooms design he
approved at 02:49 (the one-colour `-mono` renders: a row is an icon, a
name and its state, with no description line; one search on top; the
sections, then a gap, then Games, AI and Packages, then Installed; the
menu's look: a soft fill on the lit row, no accent line, no key-hint
footer). This is its first part: yay installed by itself, and a
Packages section holding every package of the official repositories.

ADR 0258's index was `pacman -Si` read into each account's cache when a
search first needed it: a pacman process of about a second on a full
repository set, once per account and per sync, and nothing a list of
every package could be read from without starting a program.

## Decision

1. **The synced databases, read directly.** `simurvan apps index`
   reads `/var/lib/pacman/sync/REPO.db` for each repository pacman.conf
   turns on, in its order, those its `Include =` files declare among them
   (read where each `Include =` stands, nested ones too, its path globbed
   as pacman's glob(3) does: `*`, `?`, `[...]` with POSIX classes and
   `\` escapes in any part, A to Z;
   the index's signature names and prints the same list): a tar archive, gzip as Arch writes it, zstd
   as `repo-add` can, or plain (xz and bzip2 are refused by name), with
   one `NAME-VERSION/desc` per package. From a `desc` it takes the name,
   version, description, both sizes and the dependencies (the graphical
   mark). A database that does not read is said and skipped (by the
   index and by a search that reads the databases itself); the others
   still read. A database unpacks to at most 1 GiB (Arch's biggest is
   tens of MB): past it, it is said, never read into memory whole. No tar or pacman library: a small ustar reader with GNU
   long names and pax paths, `flate2` and `ruzstd` (pure Rust).
   Measured on Arch's core, extra and multilib of 2026-12-29 (15,849
   packages, release build, 2-CPU sandbox): about 135 ms to read all
   three and write both files, 8 ms when both are current.
2. **The machine's own index and list.** `simurvan apps index --system`
   (root) writes `/var/cache/simurvan/packages.tsv` (ADR 0258's index,
   same format) and `packages.list`: a first line with the count, what
   it was made from (the databases' signature and the local database
   folder's time of change) and when it was made (`made=` ms since
   1970), then one row per package name, A
   to Z whatever the case, the copy pacman takes:
   `NAME TAB REPO TAB INSTALLED TAB ICON`, the icon key empty for the one
   shared package glyph (curated marks fill it in the next part). Each is
   written whole (a file of its own beside it, renamed over it), mode
   0644, in `/var/cache/simurvan` opened to 0755 whatever the hook's
   umask, and only when what it was made from changed: a package installed
   or removed writes the list again from the index, a sync reads the
   databases.
3. **A pacman hook, never in the way.** `93-simurvan-packages-index.hook`
   runs `packages-index` after every transaction (Install, Upgrade,
   Remove; any package): `timeout --kill-after=5 30 simurvan apps index
   --system`, nothing said, exit 0 whatever happened. No `AbortOnFail`.
   A sync with no transaction (`pacman -Sy` alone) leaves the machine's
   index stale until the next one.
4. **The account's own as the fallback.** Without `--system`, an
   account makes its index and list in `~/.cache/simurvan` only when
   the machine's list is missing or stale, and removes its own list once
   the machine's is current; a search reads the machine's index first,
   then the account's. The Install page still runs
   `simurvan apps index` when it opens, as before, which is now a check
   of two files when the machine's are current.
5. **Packages in the Install page.** After a gap below the sections,
   before Installed by you. Its rows come from the list file, read by a
   FileView once the page has drawn (a file, no program: ADR 0312): both
   the machine's and the account's are read and the newer by its
   `made=` shows (the machine's on a tie), so a stale machine list never
   hides a current account list after a sync with no transaction; read
   again when a file changes, the account's after each `apps index`, the
   machine's after each job. The search field says "Search 15,849 packages". A row
   is the one package glyph in the text colour at 85 % on the neutral
   tile, the name, and Install or ✓ Installed (the job's word while it
   runs). Install and Remove go through ADR 0258's sheet. The search's
   packages, after the list's own apps, are the same rows under the head
   Packages. The lit row is a soft fill: no ring, no accent.
6. **32-bit packages.** The switch row shows first only while the
   machine's `/etc/simurvan/repo.conf` says `MULTILIB=off` (read the same
   way). Its Turn on is `pkexec simurvan apps multilib on`: `MULTILIB=on`
   in that file (its other lines kept), `pacman-repo` on pacman.conf
   (ADR 0240 switches the section on), `pacman -Sy`, then the index.
   Refused with nothing changed while a pacman holds its lock, and on
   aarch64. If `pacman-repo` fails, the file is put back. `-Sy` with no
   upgrade is safe here because every Arch repository reads the same
   dated snapshot (ADR 0012): core and extra come back as they were, and
   only multilib's database is new. If the sync fails, the section stays
   on and the next update syncs it.
7. **yay, wired like the own packages (ADR 0236).** `packaging/yay/
   PKGBUILD` builds the tagged release v13.1.1 from its tarball, pinned
   by SHA-256, with upstream's Makefile (PIE, `-trimpath`, libalpm through
   cgo); its Go modules are fetched in `prepare()` with `-mod=readonly`
   and `go mod verify`, every Go cache under `$srcdir`; `check()` runs the
   built yay and holds its version. `build-packages.sh --yay`, the
   Packages workflow (built only when its version is not published) and
   `publish-github.sh` (a rebuild is other bytes) sign and publish it into
   [simurvan] with the existing key and pipeline; `iso/build.sh` takes the
   published file or builds it (cache `SIMURVAN_YAY_CACHE` in ISO E2E);
   the system image and the install's step 9 install it from the medium,
   with no network, and `pacman -Qkk yay` checks it. x86_64 only, like
   Yaru. Not in `baseline.rs`: the base set is what pacstrap installs
   from the snapshot, which does not carry it (ADR 0236 decision 6); a
   machine installed before this gets it from Packages or `sudo pacman -S
   yay`. Not in `programs.tsv`: nothing Simurvan runs starts it (ADR
   0324 lists the programs the system runs).
8. **The AUR stays out of the menu** (ADR 0258's trust line, Saman
   02:49): yay is for a person who chooses it, in a terminal. makepkg,
   which yay hands every AUR build to, refuses to run as root; yay asks
   before each build whether to show the recipe's diff. `simurvan
   update` never calls it.

## Consequences

- Listing every package costs no program: the page reads a 374 KB file.
- A search no longer waits on `pacman -Si` the first time after a sync.
- One more own package to keep: moving its pin is the tag and the
  SHA-256 together, and go.mod's `go` line against the snapshot's go.
- Rows of the curated sections keep their description line until the
  next part (the one-colour marks and Games), which brings the same row
  to every section.

## Tests

- `simurvan-cli` unit tests: `syncdb::tests` (desc fields, gzip, zstd and
  plain tar, xz said, a cut archive an error, GNU long names and pax
  paths, pacman.conf's order and only the repositories on, repositories
  an included file declares read in place, a damaged
  database said while the others read; a bench on real databases,
  ignored by default), `repo::tests` (the index read from databases with
  no pacman, kept until one changes, the machine's read first; the list
  A to Z once with its state; `make` writes 0644 whole files and again
  only what changed; `multilib on` sets the line, runs pacman-repo and
  the sync, refuses while pacman runs and on aarch64).
- `simurvan-install-core`: step 9 installs `yay` from the medium and
  checks it.
- `tests/install_packages_test.sh`: the hook and its script (run with a
  failing and a hanging stand-in: exit 0, bounded), the CLI rows, the
  shell's wiring (FileView only once wanted, fallback, reload, switch
  row, the sheet, the rail's order, the count, the head).
- `tests/yay_package_test.sh`: the recipe and its wiring; with
  `YAY_BUILD=1` (the Arch CI job) a real build through
  `build-packages.sh --only yay` and the built yay run.

Not checked: a real session (Quickshell does not run in the sandbox; the
approved mock renders stand in), a real pacman transaction running the
hook, `pkexec` and a real `multilib on`, the ISO E2E install with yay on
the medium (runs on main).
