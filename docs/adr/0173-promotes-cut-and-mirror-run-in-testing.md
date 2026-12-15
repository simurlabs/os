# 0173. Promote's cut and mirror run in testing, the environment that is to hold the repository tokens

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Amends [0144](0144-the-signing-keys-never-reach-build-code.md) decision 2
  (its table of environments and their jobs). Its body is not edited.
- Audit RV-CI-3.

## Context

ADR 0144 decision 2 lists, for each environment, its secret and the jobs
that run in it. `testing` runs Packages `publish`, `nonfree`,
`hardware-kernels-publish`, Packages (aarch64) `publish` and aarch64
publish `publish`.

`PKGS_TOKEN` (writes `simurlabs/pkgs`) and `CODEBERG_TOKEN` (writes the
Codeberg mirror) are repository secrets, which a workflow pushed to any
branch can name: with `PKGS_TOKEN` it can put an older, still validly
signed database back on a channel, or delete one. An environment's secret
is read only by a job its deployment-branch rule lets in. Every job that
reads either token already ran in an environment but two: Promote's `cut`
(`PKGS_TOKEN`) and `mirror` (`CODEBERG_TOKEN`). As long as those two ran in
none, neither token could leave the repository secrets without breaking
them.

## Decision

1. **Promote `cut` and `mirror` run in `testing`** (`main` only, no
   reviewer). ADR 0144's table, for `testing`, is read with Promote `cut`
   and `mirror` added to its jobs. Neither names a signing secret, though
   `REPO_SIGNING_SUBKEY` is a secret of `testing`;
   `tests/signing_isolation_test.sh` holds that (only `reconcile` of
   Promote names a signing secret).
2. **Where each token is to live.** `PKGS_TOKEN` in `testing`, `stable` and
   `key-transition`; `CODEBERG_TOKEN` in `testing`: the environments of the
   jobs that read them (Packages, Packages (aarch64), aarch64 publish,
   Promote, Key transition). `tests/signing_isolation_test.sh` refuses a
   job that reads either token outside one of those environments.
3. **The move itself is a settings change for Saman**, still to be made:
   a secret cannot be read back, so each token is created again in its
   environments and then deleted as a repository secret
   (`docs/ORGANIZATION.md`). Until then they are repository secrets, which
   jobs in an environment read too, so the jobs work before and after.

## Alternatives

- **A separate environment that holds only the tokens** (for example
  `repo-write`, `main` only), so the jobs that write the repository but
  sign nothing never run beside `REPO_SIGNING_SUBKEY`. Rejected for now:
  it is one more environment to create and keep in step, and `testing` is
  already limited to `main`, the same rule such an environment would have.
  The test keeps `cut` and `mirror` from naming the signing secret.

## Consequences

- `testing` holds a signing secret and runs two jobs that write without
  signing. A change that made `cut` or `mirror` name
  `REPO_SIGNING_SUBKEY` fails `tests/signing_isolation_test.sh`.
- Promote from a branch other than `main` cannot run `cut` or `mirror`
  (`testing` admits `main` only); no documented flow does that.
- Once the tokens are moved, a workflow on another branch can no longer
  read either one.
