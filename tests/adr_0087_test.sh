#!/usr/bin/env bash
# ADR 0087 (S1 of ADR 0086): the block image's ADR says what it decides,
# claims no install time, and is indexed; its parts are named.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0087-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0
ok() { local n=$1; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
ok "the ADR exists" test -n "$A"
[ -n "$A" ] || exit 1
ok "it is S1 of ADR 0086" grep -q "S1 of the plan" "$A"
for part in S1a S1b S1c S1d; do ok "it names part $part" grep -q "^- \*\*$part" "$A"; done
ok "it names the run its numbers come from" grep -q "48676311969" "$A"
ok "it says VM, not hardware" grep -q "not real" "$A"
ok "it calls the saving an estimate" grep -q "is an estimate until" "$A"
ok "it calls the size an estimate" grep -q "Estimated, not" "$A"
ok "it does not claim two independent builds match" grep -q "Not yet claimed: two independent builds" "$A"
ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
ok "the changelog has it after 0.0.1" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.0\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0087'"
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
