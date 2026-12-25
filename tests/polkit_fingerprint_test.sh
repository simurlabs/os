#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks
# ADR 0327: polkit's PAM stack with a fingerprint before the password
# (system/etc/pam.d/polkit-1): polkit's own stack as Arch ships it
# (/usr/lib/pam.d/polkit-1, polkit 128-1), after a lock check and an
# optional pam_fprintd; kept on upgrade; sudo left as it is.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
F=$ROOT/system/etc/pam.d/polkit-1
PASS=0
FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
rules=$(grep -vE '^[[:space:]]*(#|$)' "$F" | tr -s ' \t' ' ')
want='auth requisite pam_faillock.so preauth
-auth sufficient pam_fprintd.so
auth include system-auth
account include system-auth
password include system-auth
session include system-auth'
check "polkit-1: a lock check, the reader, then polkit's own stack, nothing else" test "$rules" = "$want"
check "... a PAM file" bash -c 'head -1 "$1" | grep -qx "#%PAM-1.0"' _ "$F"
check "... the reader steps aside when its module is missing (-auth), and never refuses (sufficient)" grep -qE '^-auth[[:space:]]+sufficient[[:space:]]+pam_fprintd\.so$' "$F"
check "... a locked account is refused at once, the reader never asked (requisite, Greptile on #384)" grep -qE '^auth[[:space:]]+requisite[[:space:]]+pam_faillock\.so preauth$' "$F"
check "... a locked account is refused before the reader" bash -c 'grep -vE "^[[:space:]]*#" "$1" | grep -E "pam_faillock.so preauth|pam_fprintd" | head -1 | grep -q faillock' _ "$F"
check "... no option that would hold the password back for good (timeout, max-tries)" bash -c '! grep -E "pam_fprintd" "$1" | grep -qE "timeout=|max-tries="' _ "$F"
check "the package keeps a person's edit of it (backup)" grep -qE '^backup=\(.* etc/pam\.d/polkit-1( |\))' "$ROOT/packaging/simurvan/PKGBUILD"
# sudo in a terminal reads no finger: its stack runs one module at a time,
# and an empty password to reach the reader would count as a wrong one
# (pam_faillock). It stays Arch's.
check "sudo is left as it is (no PAM file, no sudoers service of ours)" bash -c '[[ ! -e $1/system/etc/pam.d/sudo && ! -e $1/system/etc/sudoers.d ]] && ! grep -rqs "pam_service" "$1/system" "$1/crates/simurvan-install-core/src"' _ "$ROOT"
echo "polkit fingerprint: $PASS passed, $FAIL failed"
((FAIL == 0))
