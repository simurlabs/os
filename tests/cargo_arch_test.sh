#!/usr/bin/env bash
# simurvan:lane arch
# Every crate's tests on Arch, with Arch's Rust and libraries (the host
# lane's rust_test.sh runs them on the runner's toolchain).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v cargo >/dev/null || { echo "FAIL no cargo (rust)"; exit 1; }
cd "$ROOT" && cargo test --all --locked
