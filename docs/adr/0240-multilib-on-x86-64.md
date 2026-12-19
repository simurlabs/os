# ADR 0240: [multilib] on x86_64, at the dated snapshot

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0012 (Arch's repositories at a dated snapshot), ADR 0018 decision 5 (aarch64 reads only Simurvan's pinned copy), ADR 0043 (`pacman-repo.sh` keeps Simurvan's sections in `pacman.conf`)
- Changes: `packaging/pacman-repo.sh` switches Arch's `[multilib]` on in the `pacman.conf` it keeps on x86_64, reading the same dated snapshot as `[core]` and `[extra]`; `MULTILIB` in `repo.conf` (the machine's `/etc/simurvan/repo.conf` may say `off`)

## Context

Saman (2026-12-19): enable `[multilib]`. Arch's 32-bit libraries (Steam,
Wine, 32-bit games and their GPU drivers' 32-bit halves) live only there.
Until now pacman's own `pacman.conf` was kept as shipped, with
`[multilib]` commented out, so none of it could be installed without
editing the file by hand, and a hand-enabled section would have read a
live mirror next to the snapshot: a partial upgrade.

## Decision

1. **On, on x86_64.** `pacman-repo.sh`, which the ISO installer (step 9)
   and `install.sh` run on the new system's `pacman.conf` and every
   `simurvan update` runs again, switches pacman's commented
   `#[multilib]` and the commented lines right under it on. A file with
   no `[multilib]` at all gets one at its end. (Clarified 2026-12-19:
   only its `Include` and `SigLevel` lines are switched on; a commented
   `Server` line under it stays commented, since only `Include` lines are
   pointed at the snapshot and a live `Server` would be an undated
   repository beside a dated `[core]` and `[extra]`. A section left
   without an `Include` gets the managed one.)
2. **At the snapshot.** Like `[core]` and `[extra]`, its `Include` is
   `/etc/pacman.d/simurvan-archive` while that list exists (the archive's
   `$repo/os/$arch` at `SNAPSHOT`, which has `multilib` for 2026/11/29),
   else the mirrorlist. One date for every Arch repository.
3. **aarch64 keeps it off.** Arch has no `[multilib]` there; the aarch64
   `pacman.conf` still reads only Simurvan's pinned copy, and the
   sections Arch's file names stay switched off.
4. **The machine can say no.** `MULTILIB=off` in `/etc/simurvan/repo.conf`
   leaves the section as the file has it. pacman's file has no way to
   tell "switched off by its owner" from "shipped off", so a person who
   comments it out again by hand gets it back on the next update unless
   they say so there.
5. **The live ISO's own `pacman.conf` is unchanged.** The live medium
   installs from its own package files, offline; `[multilib]` there would
   only make the build host and the live session sync a database nothing
   on the medium uses. "The ISO's pacman.conf" in the request is read as
   the one the ISO writes for the installed system, which has it.

## Consequences

- A system installed from the ISO has `[multilib]` in its `pacman.conf`
  from step 9, but its database only after the first `pacman -Sy`
  (`simurvan update`, the Install section, or `install.sh`'s own sync):
  until then pacman says the database is missing, as it does for any
  repository not synced yet. Nothing in the base set comes from it.
- The NVIDIA 580 package's comment no longer says Simurvan has no
  multilib; no 32-bit half of it is built.
- Not checked: an ISO install and update in the E2E with the section on
  (x86_64 only; the sandbox here is aarch64); pacman reading it.

## Tests

- `tests/iso_test.sh`: pacman's commented section switched on and at the
  snapshot (and back on the mirrorlist without it), nothing left
  commented, `MULTILIB=off` leaves it, a file without one gets one once,
  aarch64 never has it; the x86_64 golden files carry it; a commented
  `Server` under it stays commented and a section without an `Include`
  gets the managed one, with and without the snapshot (2026-12-19).
