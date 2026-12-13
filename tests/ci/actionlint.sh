#!/usr/bin/env bash
# actionlint on every workflow (audit SH-23): their keys, expressions,
# needs and permissions, and each step's shell text through ShellCheck.
#
#   tests/ci/actionlint.sh DIR    DIR as tests/ci/lint-tools.sh made it
#
# actionlint drops its ShellCheck rule without a word, exit 0, when it
# cannot run the ShellCheck it was given. So a step with an unquoted
# expansion must be reported first; if it is not, this stops, since an
# actionlint that reads no shell text would pass anything.
#
# actionlint 1.7.12 does not know concurrency's `queue:` key
# (rhysd/actionlint#657; its fix, pull request #654, is not released yet),
# which Packages and Promote use (audit SH-15). That one message is
# ignored; any other key it does not know, there or elsewhere, still fails.
set -euo pipefail

(($# == 1)) || { echo "usage: tests/ci/actionlint.sh DIR" >&2; exit 2; }
dir=$(cd -- "$1" && pwd)
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
lint=("$dir/actionlint" -no-color -shellcheck "$dir/shellcheck")

canary=$(mktemp -d)
trap 'rm -rf -- "$canary"' EXIT
# shellcheck disable=SC2016  # the step's shell text, as a workflow holds it
printf 'on: push\njobs:\n  canary:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo $HOME\n' >"$canary/canary.yml"
if out=$("${lint[@]}" "$canary/canary.yml" 2>&1) || ! grep -q 'SC2086' <<<"$out"; then
    printf 'actionlint: its ShellCheck rule did not run (%s); nothing was checked\n%s\n' "$dir/shellcheck" "$out" >&2
    exit 1
fi

cd -- "$ROOT"
"${lint[@]}" -ignore 'unexpected key "queue" for "concurrency" section'
echo "actionlint: every workflow in .github/workflows passes, each step's shell text through $("$dir/shellcheck" --version | sed -n 's/^version: /ShellCheck /p')"
