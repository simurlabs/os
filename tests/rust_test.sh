#!/usr/bin/env bash
# The crates: formatted, clippy with every warning an error, every test.
# Then the repair's real bind mount through its pinned target (rescue.rs,
# Greptile on #453), which needs an unprivileged user and mount namespace:
# a hosted runner's AppArmor refuses those by default, so where sudo works
# without a password the restriction is lifted and the test made to run
# (SIMURVAN_REQUIRE_USERNS=1); elsewhere it is skipped and said.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
if ! command -v cargo >/dev/null; then
    [[ -n ${CI:-} ]] && { echo "FAIL no cargo"; exit 1; }
    echo "SKIP no cargo here"; exit 0
fi
fails=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
check "cargo fmt" cargo fmt --all --check
check "cargo clippy" cargo clippy --all-targets --locked -- -D warnings
check "cargo test" cargo test --all --locked
if sudo -n true 2>/dev/null; then
    if [[ -e /proc/sys/kernel/apparmor_restrict_unprivileged_userns ]]; then
        sudo -n sysctl -qw kernel.apparmor_restrict_unprivileged_userns=0
    fi
    check "the repair's real bind mount (user namespace)" env SIMURVAN_REQUIRE_USERNS=1 \
        cargo test -p simurvan-install-core --lib --locked a_real_mount_lands_in_the_pinned_directory -- --nocapture
else
    echo "SKIP the repair's real bind mount: no sudo without a password to allow user namespaces"
fi
echo "rust: $fails failed"
((fails == 0))
