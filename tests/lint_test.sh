#!/usr/bin/env bash
# The linters at their pinned releases (tests/ci/lint-tools.sh, audit
# SH-23): every shell script in the repository through ShellCheck, each
# following what it sources (-x), and every workflow through actionlint,
# which runs that ShellCheck on each step's shell text.
# tests/ci_lint_test.sh holds the lines below to every script there is.
#
# LINT_TOOLS names the directory lint-tools.sh filled (CI sets it); without
# it the tools are taken from PATH, and a machine with neither skips.
# A source= directive is read from the script's own directory (SCRIPTDIR);
# the tests' and the PKGBUILDs' are written from tests/ and from the top.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1
if [[ -n ${LINT_TOOLS:-} ]]; then
    tools=$LINT_TOOLS
    [[ -x $tools/shellcheck && -x $tools/actionlint ]] || { echo "FAIL no shellcheck and actionlint in LINT_TOOLS=$tools"; exit 1; }
    PATH=$tools:$PATH
elif command -v shellcheck >/dev/null && command -v actionlint >/dev/null; then
    tools=$(mktemp -d)
    trap 'rm -rf -- "$tools"' EXIT
    ln -s "$(command -v shellcheck)" "$tools/shellcheck"
    ln -s "$(command -v actionlint)" "$tools/actionlint"
else
    echo "SKIP no shellcheck and actionlint here (tests/ci/lint-tools.sh DIR, then LINT_TOOLS=DIR)"
    exit 0
fi
fails=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
check "the installer" shellcheck -x -P SCRIPTDIR installer/install.sh installer/lib/*.sh
check "the tests" shellcheck -x -P tests tests/run tests/*.sh tests/e2e/*.sh tests/e2e/hardware/*.sh tests/limine/*.sh tests/ci/*.sh
# The live ISO's handover from the Simurgh to the installer (boot-screen,
# ADR 0070) and the live and installed initramfs hooks too.
check "the ISO and the system's scripts" shellcheck -x -P SCRIPTDIR iso/*.sh iso/profile/profiledef.sh iso/profile/airootfs/usr/local/bin/simurvan-install iso/profile/airootfs/usr/local/lib/simurvan/netcheck iso/profile/airootfs/usr/local/lib/simurvan/live-identity iso/profile/airootfs/usr/local/lib/simurvan/boot-screen iso/profile/airootfs/root/.automated_script.sh iso/profile/airootfs/etc/initcpio/hooks/* iso/profile/airootfs/etc/initcpio/install/* system/usr/share/simurvan/bin/* system/etc/initcpio/install/*
check "the packaging scripts" shellcheck -x -P SCRIPTDIR packaging/*.sh packaging/*/*.install packaging/hardware-kernels/*.sh packaging/simurvan-nvim/*.sh
check "the PKGBUILDs" shellcheck -x -P . packaging/*/PKGBUILD
check "the tools" shellcheck -x -P SCRIPTDIR tools/*.sh
# Every workflow's keys, expressions, needs and permissions, and the shell
# text of each step, which no line above reads (actionlint.sh refuses an
# actionlint whose ShellCheck rule did not run).
check "the workflows (actionlint)" bash tests/ci/actionlint.sh "$tools"
echo "lint: $fails failed"
((fails == 0))
