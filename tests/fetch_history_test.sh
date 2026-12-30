#!/usr/bin/env bash
# simurvan:lane repo
# packaging/fetch-history.sh: a depth-1 checkout gets the whole history of its
# commit (the count simurvan's version is made of) and none of the other
# branches (the e2e/* ones held 7.7 GiB and filled the aarch64 runner's disk).
# Local repositories only; touches nothing outside a temporary directory.
# shellcheck disable=SC2015  # ok and no always succeed: A && ok || no is an if-else here
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TOOL=$ROOT/packaging/fetch-history.sh
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
no() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
export HOME=$T/home GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"
git config --global init.defaultBranch main
git config --global protocol.file.allow always

# The "server": 5 commits on main and an e2e branch with a blob of its own.
S=$T/server
git init -q "$S"
for i in 1 2 3 4 5; do
    echo "$i" >"$S/f"
    git -C "$S" add f && git -C "$S" commit -qm "c$i"
done
git -C "$S" checkout -q -b e2e/iso-1
head -c 300000 /dev/urandom >"$S/screen.png"
git -C "$S" add screen.png && git -C "$S" commit -qm "e2e logs"
blob=$(git -C "$S" rev-parse HEAD:screen.png)
git -C "$S" checkout -q main

# What actions/checkout makes with fetch-depth 1.
C=$T/checkout
git init -q "$C"
git -C "$C" remote add origin "file://$S"
git -C "$C" fetch -q --no-tags --depth=1 origin "$(git -C "$S" rev-parse main)"
git -C "$C" checkout -q FETCH_HEAD
[[ $(git -C "$C" rev-list --count HEAD) == 1 ]] && ok || no "the depth-1 checkout is not shallow to start with"

out=$(cd "$C" && bash "$TOOL" 2>&1) && ok || no "tool failed: $out"
[[ $(git -C "$C" rev-list --count HEAD) == 5 ]] && ok || no "HEAD's history is not whole: $(git -C "$C" rev-list --count HEAD) commits"
[[ $(git -C "$C" rev-parse --is-shallow-repository) == false ]] && ok || no "still shallow"
git -C "$C" cat-file -e "$blob" 2>/dev/null && no "the e2e branch's blob was fetched" || ok
[[ -z $(git -C "$C" for-each-ref) ]] && ok || no "refs were fetched: $(git -C "$C" for-each-ref)"
grep -q 'fetch-history: 5 commits' <<<"$out" && ok || no "no count in its output: $out"

# A named branch comes as origin/BRANCH, history and all; the e2e one still does not.
out=$(cd "$C" && bash "$TOOL" main 2>&1) && ok || no "tool with a branch failed: $out"
[[ $(git -C "$C" rev-parse origin/main) == "$(git -C "$S" rev-parse main)" ]] && ok || no "origin/main is not the server's main"
git -C "$C" cat-file -e "$blob" 2>/dev/null && no "naming main fetched the e2e branch's blob" || ok
[[ $(git -C "$C" for-each-ref | wc -l) == 1 ]] && ok || no "refs besides origin/main: $(git -C "$C" for-each-ref)"
out=$(cd "$C" && bash "$TOOL" nosuchbranch 2>&1) && no "a missing branch did not fail" || ok

# A checkout that is already whole: nothing to do, no failure.
out=$(cd "$C" && bash "$TOOL" 2>&1) && ok || no "a whole checkout failed: $out"

printf 'fetch_history_test: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
