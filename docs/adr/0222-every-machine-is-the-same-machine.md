# ADR 0222: Every machine is the same machine

- Status: proposed (2026-12-17)
- Builds on: ADR 0029 (the machine's state as facts, not migrations),
  ADR 0012 (the dated Arch snapshot, and the move to a newer one), ADR 0131
  (a fact that cannot stop the boot never holds back an update; skipped
  facts are tried again), ADR 0220 (bash-completion, fzf, pkgfile and
  `pkgfile-update.timer`), ADR 0221 (fwupd, its files, and the consent that
  unmasks `fwupd-refresh.timer`), ADR 0210 (the Updates panel reads
  `simurvan update --dry-run --json`), ADR 0028 (where Simurvan's files
  live)

## Context

Saman (2026-12-17): "all must be one, no difference": every installed
machine must end up as a fresh install is.

It was not so. A package added to `installer/packages/base.txt` (fwupd,
ADR 0221; pkgfile, fzf, bash-completion, ADR 0220), a unit the install
enables or masks (`pkgfile-update.timer`; `fwupd-refresh.timer`,
`passim.service`) and a file it copies into `/etc` (fwupd's `fwupd.conf`,
the LVFS remote) reached only machines installed after the change.
`simurvan update` upgrades what is installed (`pacman -Su`) and converges
the state facts of ADR 0029, which covered the kernel command line, TRIM,
the hardware rows, the fallback image and the display fallback, but not the
base set. Each of these lists was also written twice: once in the ISO's
installer (`simurvan-install-core`'s `steps.rs`), once in
`installer/install.sh`.

## Decision

1. **One definition, shipped.** The base set is two files:
   - `installer/packages/base.txt`, with the installer's own base set
     (`BASE_KERNEL`, the CPU's microcode, `BASE_TOOLS`, `DEVELOPER`), now
     in `simurvan-system`'s `baseline` module, whose `package_list(arch)`
     is what pacstrap installs on that architecture and what the update
     holds every machine of it to;
   - `system/usr/share/simurvan/baseline.conf`: `enable UNIT`, `mask
     UNIT`, `mask-until-consent UNIT` and `config MODE SOURCE TARGET`
     lines (a line of any other shape, a unit by path, a file outside
     `/usr/share/simurvan/` or `/etc/`, is refused and changes nothing).

   The ISO's installer compiles both in; `install.sh` reads
   `baseline.conf` from its checkout (`apply_baseline`); the simurvan
   package ships both (`/usr/share/simurvan/packages/base.txt`,
   `/usr/share/simurvan/baseline.conf`), so the update that upgrades
   simurvan reads the new lines right after its own transaction.
   `tests/baseline_test.sh` runs `install.sh`'s commands against the file
   and fails when either installer spells out a unit or file the file
   lists. The first-boot units (`simurvan-firstboot`,
   `simurvan-apps-online`) stay the installer's alone: they run once on a
   new install. `fstrim.timer` stays its own fact.

2. **Three state facts, inside the update.** `packages`, `units` and
   `configs` (in `simurvan state`, in doctor) compare what takes effect,
   as every ADR 0029 fact does, and are made true between the update's pre
   and post snapshots, so the health check, the trial boot and the undo
   cover them like the packages. None is critical (ADR 0131): a missing
   tool never undoes a security update.
   - **packages.** A whole upgrade puts the base packages the machine
     lacks in its own transaction (`pacman -Su --needed NAME...`, and the
     same targets for the download before the snapshot, ADR 0019), from
     the databases it just synced: never a partial upgrade. `--add` keeps
     its rule (refused while anything has an upgrade) and adds no base
     package to its transaction; after either transaction the `packages`
     fact installs what the newly shipped list names (`pacman -S --needed`,
     snap-pac skipped, inside the pair). `--state-only` runs no pacman and
     leaves this fact alone (it is not read, not applied, not written down
     as skipped). A package the synced repositories do not offer is not
     tried; it is said. A package another one provides counts as
     installed. An install that fails having changed nothing is skipped
     and tried again (ADR 0131); one that changed pacman's database before
     failing fails the update, which is then undone.
   - **units.** Each `enable` unit enabled (every link `systemctl enable`
     makes, naming this unit), each `mask` unit masked. A unit masked by
     the admin, not installed, or whose alias another unit holds (another
     login manager's `display-manager.service`) is kept and said.
   - **The firmware consent (ADR 0221) wins.** `mask-until-consent
     fwupd-refresh.timer` is masked only while `/etc/simurvan/firmware-consent`
     is not yes; with yes, no update masks it, and a timer masked anyway
     is said, with the command that unmasks it. The LVFS remote's
     `Enabled=` follows the answer: Simurvan's own copy is written with it,
     and a remote that is on without a yes is turned off, the person's
     other edits kept.
   - **configs.** A missing file is copied with its mode. One that is
     Simurvan's text holds. One that is an older text Simurvan wrote (its
     md5 is in the record) or the package's own untouched copy (pacman's
     `%BACKUP%` md5) is replaced, as on a fresh install. Anything else is
     the person's edit: kept, and named by `simurvan state` and doctor
     (ADR 0028: the machine's `/etc` is the person's).

3. **A deliberate removal is the person's (decision for the owner).**
   What a machine has had of the base set is written down in
   `/var/lib/simurvan/baseline.json` (packages installed, units enabled or
   masked, files placed with their md5), by the install and by every
   update. Inside the root, so an undone update did not bring what it
   recorded. A base package missing from a machine that never had it is
   installed once; one the record lists (the person ran `pacman -R`) is
   not reinstalled on every update. The same holds for a unit the person
   disabled or unmasked after Simurvan set it. **The difference is never
   silent**: `simurvan state` gives the fact as kept with every name
   ("differs from a fresh install: removed on this machine, not put back:
   fzf"), and doctor's state check names it. Saman asked for no
   difference at all; the other choice is one line in
   `baseline::packages_status` (ignore the record), at the cost of undoing
   a person's `pacman -R` at every update. This ADR proposes the record,
   and asks him to choose.

4. **Seen before it runs.** `simurvan update --dry-run` lists each base
   package it would add as `NAME (new)`; `--json` gives it `"added":
   true`, and the Updates panel says "new: every Simurvan system has it".

## Consequences

- A machine installed before this change converges on the second update
  after it: the first runs the old `simurvan`, which upgrades to the
  package that carries the facts. From then on a line added to either file
  reaches every machine in the update that brings it: the base set is read
  from the shipped files after the transaction. Packages added to the
  installer's base set in Rust (`BASE_TOOLS`, `DEVELOPER`) are compiled
  into the program, so they arrive one update later than a line of
  `base.txt`.
- A package removed from the base set is not removed from machines; that
  stays a choice for a later ADR.
- An update that brings base packages is bigger than its upgrades; the
  dry run and the panel say which.
- `install.sh` enables what the ISO enables (the snapshot timers,
  Bluetooth, power profiles, greetd) and keeps a file it placed before and
  the person edited.

## Verification

Unit tests on the fake machine (`baseline.rs`): an old machine gets the
missing package, the unit, the masks and both files, and the record; a
second run changes nothing and runs nothing; a removed package, a disabled
timer and an unmasked unit are kept and said; consent yes leaves the timer
unmasked and the remote on; without consent an edited remote is turned off
and its edit kept; an edited `fwupd.conf` is kept and the package's own
replaced; a failed install that changed nothing is skipped and written
down, one that changed the system fails the update; a package the
repositories lack is said, not tried; `--state-only` asks pacman nothing;
another login manager is kept; a machine without the shipped files is left
alone; the dry run lists `fzf (new)`; MD5 against RFC 1321's vectors.
`tests/baseline_test.sh` (install.sh and steps.rs held to one file),
`tests/firmware_test.sh`, `tests/shell_updates_test.sh`, doctor's
state tests.

Not verified on a real machine or in the ISO E2E: a whole
`simurvan update` that installs base packages with pacman against the
signed repository, and `install.sh`'s new enables on an existing system.
