# ADR 0375: Release candidates by name; stable is their release

- Status: proposed (2026-12-30; Saman: "rc is a version I declare, users on rc update to it; stable is the same bytes when I release it"; "drop the weekly cut and the soak"; "very solid, safe and stable")
- Date: 2026-12-30
- Builds on: ADR 0013 (stable by promotion), ADR 0020 (the mirror), ADR 0144 (the stable environment), ADR 0145 (key transition), ADR 0374 (the channels)
- Changes: `.github/workflows/promote.yml`, `.github/workflows/ci.yml` (the lock check), `packaging/channel-lock.sh`, `packaging/promote-pr.sh` (new), `packaging/publish-github.sh` and `packaging/mirror-sync.sh` (the `rc` channel), `docs/RELEASING.md`, `tests/promote_test.sh`, `tests/repo_hygiene_test.sh`

## Context

ADR 0013 cut testing into a stable lock every Monday and published it
after seven days. Nobody named what was cut: stable was whatever testing
held that Monday, a week late. ADR 0374 gave machines three channels; the
middle one, Release candidate, needs a set of files someone chose and
named, and Stable should be that set, released.

## Decision

1. **A candidate is named.** Promote's *candidate* run (by hand, with the
   version, as Cargo.toml has it: `0.2.0-rc.1`, or `0.2.0` for a release's
   last candidate) copies testing's packages and signatures into the
   `candidates` store and opens a pull request with
   `packaging/channels/rc.lock`: the files, their SHA-256, `channel=rc`
   and `version=`. Nothing is cut otherwise.
2. **The version is held.** `channel-lock.sh verify` refuses a lock whose
   simurvan package is not its version (0.2.0-rc.1 is pkgver
   0.2.0rc1.rN.gHASH), on the pull request (CI) and before publishing.
   With ADR 0013's checks: every file in candidates, unchanged, signed by
   a trusted key, no version older than the lock it replaces unless the
   lock says `rollback=yes`.
3. **Merging is the decision, at once.** A candidate may be served from
   its cut and a release from its release (`soak_until` is that moment):
   no soak. The *release* run opens a pull request whose `stable.lock` is
   the current candidate's entries, unchanged (`channel-lock.sh
   release`); merging it releases them.
4. **One reconcile for both channels.** When a lock changes on main, and
   daily so a missed publish heals, each channel whose lock is due and
   whose database serves anything else is published from candidates with
   exactly those files and signatures, one at a time, in the stable
   environment (its reviewer approves each run, ADR 0144), checked against
   the lock after. During a key transition nothing is reconciled (ADR
   0145), and the lock's keyring must trust the signing key, as before.
5. **Mirrored like the others.** rc and rc-aarch64 join the Codeberg copy
   (ADR 0020); publish-github.sh and mirror-sync.sh know `rc`. There is no
   rc-nonfree, as there is no stable-nonfree.

## Consequences

- Stable is exactly what was tested as a candidate, never rebuilt.
- A release is two merges Saman makes (the candidate, then its release),
  each with its checks and an approved publish.
- No scheduled cut: if nobody names a candidate, rc and stable stay as they
  are, and Edge keeps moving.
- A machine with a -nonfree package installed cannot follow rc or stable
  until those channels publish nonfree too (pacman-repo refuses and says
  why, ADR 0043); this was already so for stable.
