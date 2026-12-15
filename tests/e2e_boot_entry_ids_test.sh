#!/usr/bin/env bash
# ADR 0178: Limine names an entry in the boot variables by an identifier
# it derives from the entry's path. An installed system's config is the
# menu (`Simurvan`, `Advanced-options.New-kernel--trial-`, ...), but a
# config a rollback wrote is flat (`simurvan`, `simurvan-trial`, ...)
# until the boot check gives it the menu again. So the installed-system
# E2E (tests/e2e/iso-guest.sh, the hardware harness's guests) reads a
# boot variable through is_normal, is_slot, is_trial or entry_in_config,
# which take either layout, never against one flat identifier written
# out: PR #263's first run failed boot 12 ("X normal entry: Simurvan")
# on `[[ $(efivar LoaderEntrySelected) == simurvan ]]`.
#
# FILES=... checks other files (the proof runs it on the script before).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
read -r -a files <<<"${FILES:-$ROOT/tests/e2e/iso-guest.sh}"
fail=0
for f in "${files[@]}"; do
    [[ -f $f ]] || { echo "FAIL: $f is missing"; fail=1; continue; }
    # A boot variable compared with a flat identifier spelled out.
    hits=$(grep -n -E 'efivar Loader[A-Za-z]+\)"? *(==|!=) *"?simurvan(-[a-z0-9-]+)?"?([[:space:]]|$|\]\])' "$f")
    if [[ -n $hits ]]; then
        echo "FAIL: $f compares a boot variable with one layout's identifier; use is_normal, is_slot, is_trial or entry_in_config:"
        printf '  %s\n' "$hits"
        fail=1
    fi
    # The helpers take both layouts.
    grep -qxF "is_normal() { [[ \$1 == Simurvan || \$1 == simurvan ]]; }" "$f" ||
        { echo "FAIL: $f: is_normal does not take both Simurvan and simurvan"; fail=1; }
done
((fail == 0)) && echo "PASS: the E2E reads boot variables in either layout (${#files[@]} file(s))"
exit "$fail"
