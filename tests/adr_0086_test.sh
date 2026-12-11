#!/usr/bin/env bash
# ADR 0086 (install speed program): the baseline table's steps add up to
# its stated total, the plan names S0 to S5, and the index lists it.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0086-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0
ok() { local n=$1; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
ok "the ADR exists" test -n "$A"
[ -n "$A" ] || exit 1
sum=$(awk -F'|' '/^\| step [0-9]+ /{gsub(/ /,"",$4); s+=$4} END{printf "%.1f", s}' "$A")
want=$(sed -n 's/^Baseline total: \([0-9.]*\) s.*/\1/p' "$A")
ok "baseline steps add up ($sum vs $want)" test "$sum" = "$want"
for s in S0 S1 S2 S3 S4 S5; do ok "plan names $s" grep -q "^- \*\*$s" "$A"; done
ok "says VM, not hardware" grep -qi "VM" "$A"
ok "no record claimed" bash -c "! grep -qi 'record reached' '$A'"
ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
