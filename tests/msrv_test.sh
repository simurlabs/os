#!/usr/bin/env bash
# Every crate still builds on the oldest Rust it says it supports
# (rust-version in Cargo.toml), with its own target directory so it never
# waits on the other cargo runs. Needs rustup; CI installs that toolchain.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
msrv=$(sed -n 's/^rust-version = "\(.*\)"$/\1/p' Cargo.toml)
[[ -n $msrv ]] || { echo "FAIL no rust-version in Cargo.toml"; exit 1; }
if ! command -v rustup >/dev/null || ! rustup run "$msrv" cargo --version >/dev/null 2>&1; then
    [[ -n ${CI:-} ]] && { echo "FAIL no Rust $msrv (rustup toolchain install $msrv)"; exit 1; }
    echo "SKIP no Rust $msrv here (rustup toolchain install $msrv)"; exit 0
fi
if CARGO_TARGET_DIR=$ROOT/target/msrv rustup run "$msrv" cargo check --all --locked; then
    echo "ok   every crate checks on Rust $msrv"
else
    echo "FAIL a crate does not check on Rust $msrv"; exit 1
fi
