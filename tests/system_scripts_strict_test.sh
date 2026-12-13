#!/usr/bin/env bash
# The programs the installed system runs at boot, at the login screen and
# in a session (system/usr/share/simurvan/bin), and the mkinitcpio hooks
# that build its boot images (system/etc/initcpio/install), pass two of
# ShellCheck's optional checks on top of its default ones (audit UI-19):
# no command's failure is hidden unsaid (SC2312,
# check-extra-masked-returns: a failure that is meant to read as "nothing"
# says `|| true`), and every `case` says what happens to what it does not
# name (SC2249, add-default-case).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v shellcheck >/dev/null || { echo "missing: shellcheck"; exit 1; }
mapfile -t files < <(find "$ROOT/system/usr/share/simurvan/bin" -maxdepth 1 -type f | sort)
((${#files[@]} > 10)) || { echo "FAIL the programs are not where this test looks"; exit 1; }
mapfile -t hooks < <(find "$ROOT/system/etc/initcpio/install" -maxdepth 1 -type f | sort)
((${#hooks[@]} > 0)) || { echo "FAIL the mkinitcpio hooks are not where this test looks"; exit 1; }
files+=("${hooks[@]}")
if out=$(shellcheck -x -P SCRIPTDIR -o check-extra-masked-returns,add-default-case -f gcc "${files[@]}" 2>&1); then
    printf 'system scripts strict: %d programs and hooks, 0 findings\n' "${#files[@]}"
else
    printf '%s\n' "$out"
    printf 'FAIL system scripts strict: %d findings\n' "$(grep -c ': note: \|: warning: \|: error: \|: style: ' <<<"$out")"
    exit 1
fi
