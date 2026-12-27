#!/usr/bin/env bash
# iso/fetch-fonts.sh rides out a short outage of the release host
# (ADR 0343): on 2026-12-27 the ISO build stopped on four HTTP 503s from
# GitHub's release downloads inside curl's default seconds of retries.
# Each download now retries any error for about a minute, then the
# checksum still decides.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
f=$ROOT/iso/fetch-fonts.sh
PASS=0 FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
line=$(grep -E '^\s*curl ' "$f")
check "one download line" test "$(grep -cE '^\s*curl ' "$f")" -eq 1
check "retries at least six times" grep -qE -- '--retry ([6-9]|[1-9][0-9])\b' <<<"$line"
check "retries any error, 503 included" grep -qF -- '--retry-all-errors' <<<"$line"
check "waits between tries" grep -qE -- '--retry-delay [0-9]+' <<<"$line"
check "gives up on a dead host" grep -qE -- '--connect-timeout [0-9]+' <<<"$line"
check "the checksum still decides" grep -qF 'sha256sum -c --quiet -' "$f"
printf 'fetch fonts retry: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
