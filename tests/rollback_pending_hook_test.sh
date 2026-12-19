#!/usr/bin/env bash
# The pacman hook that refuses every transaction between `simurvan
# rollback` and the restart (audit SY-9): its own check, read from the
# hook file and run against a marker in a temp dir, refuses only while the
# marker is there, says the marker's words, and runs before the
# transaction with AbortOnFail.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
HOOK=$ROOT/system/usr/share/libalpm/hooks/00-simurvan-rollback-pending.hook
MARKER=/run/simurvan/rollback-pending
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

for line in 'When = PreTransaction' 'AbortOnFail' 'Type = Package' 'Target = *' \
    'Operation = Install' 'Operation = Upgrade' 'Operation = Remove'; do
    check "the hook says: $line" grep -qxF -- "$line" "$HOOK"
done

# The script inside `Exec = /usr/bin/sh -c '...'`, with the marker moved.
script=$(sed -n "s|^Exec = /usr/bin/sh -c '\(.*\)'\$|\1|p" "$HOOK")
check "the hook runs one sh -c script that reads $MARKER" grep -qF -- "$MARKER" <<<"$script"
script=${script//"$MARKER"/"$work/rollback-pending"}

check "with no marker, pacman goes ahead" sh -c "$script"
printf 'restart now\n' >"$work/rollback-pending"
out=$(sh -c "$script" 2>&1)
code=$?
check "with the marker, the transaction is refused" test "$code" -ne 0
check "and the refusal says the marker's words" test "$out" = 'restart now'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
