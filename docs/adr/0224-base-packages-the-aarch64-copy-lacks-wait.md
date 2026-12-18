# ADR 0224: Base packages the aarch64 copy lacks wait for its next date

- Status: proposed (2026-12-17)
- Builds on: ADR 0016 and ADR 0017 (the aarch64 copy: a lock per snapshot
  date, published once from main and never changed), ADR 0220 (the
  terminal: bash-completion, fzf, pkgfile), ADR 0221 (fwupd), ADR 0222
  (every machine is the same machine: `base.txt` and `BASE_TOOLS`)

## Context

ADR 0220 and ADR 0221 put bash-completion, fzf, pkgfile and fwupd in
`installer/packages/base.txt`. Every name in `base.txt` is a root of the
aarch64 copy (`packaging/aarch64-snapshot.sh roots`), so the aarch64 jobs
stopped: the copy for 2026-11-29 does not have them.

Adding them to `packaging/aarch64.lock` for the same date does not work.
That date is published (the releases `aarch64-core-2026.11.29` and
`aarch64-extra-2026.11.29` of the package repository), a published date is
never changed (`aarch64-publish.yml`), and CI fetches a published date's
files from those releases only: the new files are not there. A new date
means moving the whole snapshot (`packaging/snapshot.conf`, every
package), which belongs in the weekly snapshot move, not in a panel pull
request.

## Decision

1. The four packages leave `base.txt`. bash-completion, pkgfile and fwupd
   go in `BASE_TOOLS` and fzf stays in `DEVELOPER`
   (`crates/simurvan-system/src/baseline.rs`), as xdg-desktop-portal-gtk
   and qrencode already do. The ISO's installer and `simurvan update`
   (ADR 0222) still give them to every x86_64 machine.
2. On aarch64 they come with the first snapshot move after this pull
   request is merged, which locks them; the lines then move back to
   `base.txt`.
3. Nothing breaks where they are missing: the bashrc reads fzf's key
   bindings, bash-completion and pkgfile only where installed, the
   Firmware panel says when fwupd is not installed, `simurvan update`
   installs only what the repositories offer (`pacman -Slq`), and a unit
   of a package not installed is not enabled.
4. `tests/baseline_test.sh` checks that every `base.txt` name is in the
   aarch64 lock or is one of our own packages, so this fails in the
   Shell job, in seconds, instead of in the aarch64 jobs.

## Consequences

- aarch64 machines lack Tab completion for options, Ctrl+R as a list, the
  package name of a missing program and firmware updates until the next
  snapshot move. x86_64 is unchanged.
- The lock stays exactly as `aarch64-snapshot.sh lock` wrote it.
- Not verified here: the aarch64 jobs and the ISO build run only in CI.
