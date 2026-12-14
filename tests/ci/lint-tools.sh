#!/usr/bin/env bash
# CI's linters at pinned releases (audit SH-23): ShellCheck, the gate of
# every shell script, and actionlint, which checks the workflows and runs
# that ShellCheck on each step's shell text.
#
#   tests/ci/lint-tools.sh DIR    DIR/shellcheck and DIR/actionlint
#
# The runner image's ShellCheck is whatever its system ships: 0.9.0 on
# one image release, 0.11.0 on the next, and the two do not agree on this
# repository (0.9.0 reports SC2317 and SC2015 where 0.11.0 reports
# nothing). The hosted runner label moving would turn the gate red, or quiet, on a
# pull request that changed no script. Here each tool is the release
# named below, its archive checked against its SHA-256 before it is
# unpacked (tests/pinned-fetch.sh: network failures tried again, any other
# failure at once). A new release is a change to this file and nothing
# else; the SHA-256 is the one GitHub lists for the release asset.
# x86_64 (the runners) and aarch64 (people's machines).
set -euo pipefail

SHELLCHECK_VERSION=0.11.0
ACTIONLINT_VERSION=1.7.12

(($# == 1)) || { echo "usage: tests/ci/lint-tools.sh DIR" >&2; exit 2; }
dir=$1
case $(uname -m) in
    x86_64)
        sc_arch=x86_64 sc_sum=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198
        al_arch=amd64 al_sum=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 ;;
    aarch64)
        sc_arch=aarch64 sc_sum=12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588
        al_arch=arm64 al_sum=325e971b6ba9bfa504672e29be93c24981eeb1c07576d730e9f7c8805afff0c6 ;;
    *) echo "lint-tools: no pinned build for $(uname -m)" >&2; exit 1 ;;
esac

# shellcheck source=tests/pinned-fetch.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../pinned-fetch.sh"
mkdir -p -- "$dir"

sc=shellcheck-v$SHELLCHECK_VERSION.linux.$sc_arch.tar.xz
pinned_fetch "https://github.com/koalaman/shellcheck/releases/download/v$SHELLCHECK_VERSION/$sc" "$dir/$sc" "$sc_sum" ||
    { echo "lint-tools: ShellCheck $SHELLCHECK_VERSION not fetched" >&2; exit 1; }
tar -xJf "$dir/$sc" -C "$dir" --strip-components=1 "shellcheck-v$SHELLCHECK_VERSION/shellcheck"

al=actionlint_${ACTIONLINT_VERSION}_linux_$al_arch.tar.gz
pinned_fetch "https://github.com/rhysd/actionlint/releases/download/v$ACTIONLINT_VERSION/$al" "$dir/$al" "$al_sum" ||
    { echo "lint-tools: actionlint $ACTIONLINT_VERSION not fetched" >&2; exit 1; }
tar -xzf "$dir/$al" -C "$dir" actionlint

"$dir/shellcheck" --version | grep -qx "version: $SHELLCHECK_VERSION" ||
    { echo "lint-tools: $dir/shellcheck is not ShellCheck $SHELLCHECK_VERSION" >&2; exit 1; }
[[ $("$dir/actionlint" -version | head -n1) == "$ACTIONLINT_VERSION" ]] ||
    { echo "lint-tools: $dir/actionlint is not actionlint $ACTIONLINT_VERSION" >&2; exit 1; }
echo "lint-tools: ShellCheck $SHELLCHECK_VERSION and actionlint $ACTIONLINT_VERSION in $dir"
