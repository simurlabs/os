# Contributing

Thank you for helping. The project's first principle is stability, so the
bar for changes is high and explicit.

## Before you code
- Open an issue for anything bigger than a bug fix. Proposals must answer:
  *what could this break, and how is it rolled back?*
- Architecture changes need an ADR in `docs/adr/`.

## Local checks (CI runs the same)
```sh
cargo fmt --all --check
cargo clippy --all-targets -- -D warnings
cargo test --all
shellcheck -x -P installer installer/install.sh installer/lib/*.sh
bash tests/installer_test.sh
```

## Pull request checks
- Every push to a pull request runs the fast checks (the CI workflow).
- The slow VM workflows (ISO E2E, E2E) run on a pull request only once it
  carries the `full-ci` label: put it on when the change is ready to be
  proven whole (putting it on starts them, and every later push runs them
  again), and always before it is merged. They also run on every merge to
  `main` and by hand (Actions, Run workflow). See ADR 0244.

## Rules
- No `unwrap()` outside tests; no `unsafe`.
- Library crates return typed errors; only the CLI prints and exits.
- Anything that changes the system must have a dry-run path and run after a
  snapshot.
- Every file write is atomic.
- New behaviour comes with tests; bug fixes come with a regression test.
- Commits follow [Conventional Commits](https://www.conventionalcommits.org):
  `feat(config): …`, `fix(doctor): …`.
- Update `CHANGELOG.md` under *Unreleased*.

## Code of conduct
See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
