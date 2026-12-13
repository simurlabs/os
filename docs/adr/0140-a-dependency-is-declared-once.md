# 0140. A dependency the workspace's crates share is declared once

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Builds on: [0002](0002-rust-core.md) (Rust and the workspace). Edits nothing.
- Audit RC-23 (info), the part Saman chose here: shared dependencies in the workspace, the duplicate test dependencies gone; the terminal crates' move (ratatui 0.30, crossterm 0.29) later.

## Context

`sha2 0.10` was declared three times (cli, doctor, install-core) and
`rustix 0.38` twice (install-core, installer), each its own line to keep
in step by hand: a version bump that missed one line would build two
copies of the crate, or two different ones. simurvan-config listed `toml`
again under `[dev-dependencies]` and simurvan-cli `serde_json`, though a
crate's tests already have its dependencies.

## Decision

1. **A dependency two crates take at one version is a workspace
   dependency** (`[workspace.dependencies]`, `.workspace = true` in the
   crates, features per crate): `sha2` and `rustix 0.38` join the five
   already there. `rustix 1` in simurvan-status stays its own until the
   terminal crates move and the installer can take it too.
2. **No crate lists a dependency twice**: the `toml` and `serde_json`
   test-only lines go.
3. `crates/simurvan-config/tests/workspace_manifests.rs` holds 1 and 2,
   so a new crate or a new dependency that breaks them fails `cargo test`.

## Consequences

- `Cargo.lock` does not change: the same versions resolve as before.
- Not decided here: which Rust release builds CI and checkouts
  (`rust-toolchain.toml` keeps `channel = "stable"`).
- Later (RC-23's rest): ratatui 0.30 with crossterm 0.29 removes the
  duplicate rustix, lru, unicode-width and hashbrown versions; the
  installer's QR test's `rqrr` (and the `image` crate it pulls in) could
  give way to a check of `qrcode`'s own matrix; `clippy::indexing_slicing`
  for non-test code.
