#!/usr/bin/env bash
# ADR 0139 (audit IC-16): the block image's shared identity is written
# down: what every install from one ISO shares, what each machine has of
# its own, why nothing is changed, and what is not tested yet; indexed,
# and in the changelog.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0139-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0
ok() { local n=$1; shift; if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
ok "the ADR exists" test -n "$A"
[ -n "$A" ] || exit 1
ok "it answers 0087 decision 4's open question" grep -qF "0087-the-new-system-is-one-block-image.md) decision 4" "$A"
for shared in "metadata_uuid" "UUID_SUB" "chunk tree" "@home"; do
    ok "it names what is shared: $shared" grep -qF "$shared" "$A"
done
ok "it says each machine's own file system UUID comes from btrfstune -M" grep -qF "btrfstune -M" "$A"
ok "it says btrfstune cannot change subvolume UUIDs" grep -qF "btrfstune(8) has no option for subvolume UUIDs" "$A"
ok "it says what send/receive keys on" grep -qF "received_uuid" "$A"
ok "it says the two-disk case is not tested" grep -qF "Not tested yet" "$A"
ok "it changes no code" grep -qF "Documentation only: no code changes." "$A"
RI=$ROOT/crates/simurvan-install-core/src/root_image.rs
BI=$ROOT/crates/simurvan-install-core/src/block_image.rs
ok "the code it describes is as it says: a derived device UUID" grep -qF 'pub fn device_uuid(' "$RI"
ok "... given to mkfs.btrfs" grep -qF '"--device-uuid",' "$RI"
ok "... and btrfstune -M" grep -qF 'args: vec!["-M".into()' "$BI"
never() { ! grep -qF "$1" "$2"; }
ok "... never -U" never '"-U".into()' "$BI"
ok "the index lists it" grep -qF "$(basename "$A")" "$ROOT/docs/adr/README.md"
printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
