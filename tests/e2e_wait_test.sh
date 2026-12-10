#!/usr/bin/env bash
# shellcheck disable=SC2016  # the greps below look for the scripts' literal text
# A wait in the live ISO's E2E script never outlives its VM (audit
# FLAKE-3). ISO E2E jobs 145669023683, 146088351618 and 146421694576 ended
# in "the VM did not power off within its limit of 1200 s" and nothing
# else: the installer never acted on an Enter (or R), and iso-live.sh
# waited up to 900 s, then 2400 s, for an install that had not begun.
# Checked here, on the VM's clock (a stand-in /proc/uptime):
# - e2e_wait (tests/e2e/live-lib.sh) ends E2E_REPORT_RESERVE s before
#   E2E_VM_LIMIT, says so (E2E_WAIT_CUT), and otherwise waits its own
#   seconds, or not at all once its condition holds;
# - the runner hands the VM's limit to the guest (e2e_live_script LIMIT,
#   tests/e2e/host-lib.sh), and iso-x86_64.sh hands it the install VM's;
# - iso-live.sh has no long wait of its own any more, and checks that
#   the install began after each key that begins one.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E2E=$ROOT/tests/e2e
PASS=0 FAIL=0
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# --- e2e_wait, in a shell of its own per case ------------------------------
# wait_case UPTIME LIMIT SECS READY_AT: prints "STATUS CUT UPTIME_AT_END";
# the condition holds from READY_AT (VM seconds) on, never when it is -.
wait_case() {
    bash -c '
        E2E_UPTIME=$1/uptime
        printf "%s.42 1.00\n" "$2" >"$E2E_UPTIME"
        # shellcheck source=tests/e2e/live-lib.sh
        source "$0"
        E2E_VM_LIMIT=$3
        sleep() { local u; u=$(e2e_uptime); printf "%s.42 1.00\n" $((u + 1)) >"$E2E_UPTIME"; }
        at=$5
        ready() { [[ $at != - ]] && (($(e2e_uptime) >= at)); }
        e2e_wait "$4" ready
        printf "%s %s %s\n" $? "$E2E_WAIT_CUT" "$(e2e_uptime)"
    ' "$E2E/live-lib.sh" "$work" "$@"
}
is() { [[ $1 == "$2" ]] || { printf '  got "%s", want "%s"\n' "$1" "$2"; return 1; }; }

ok "a condition that holds: no wait" is "$(wait_case 300 1200 60 0)" "0 0 300"
ok "a condition that comes: waited for, not cut" is "$(wait_case 300 1200 60 330)" "0 0 330"
ok "no limit known: the wait's own seconds, then 1" is "$(wait_case 300 0 600 -)" "1 0 900"
ok "inside the limit: the wait's own seconds" is "$(wait_case 300 1200 60 -)" "1 0 360"
ok "the old 2400 s wait in a 1200 s VM: ends at 1110 s, cut" is "$(wait_case 300 1200 2400 -)" "1 1 1110"
ok "already past the reserve: tried once, ends at once" is "$(wait_case 1150 1200 60 -)" "1 1 1150"
ok "a condition that comes before the cut still counts" is "$(wait_case 300 1200 2400 1000)" "0 0 1000"

# --- the runner hands the limit to the guest -------------------------------
# shellcheck source=tests/e2e/host-lib.sh
source "$E2E/host-lib.sh"
e2e_live_script iso "$work/live.sh" 1200
ok "e2e_live_script LIMIT: the guest's E2E_VM_LIMIT" grep -qx 'E2E_VM_LIMIT=1200' "$work/live.sh"
ok "  set after live-lib.sh's default, before the test's script" bash -c "
    d=\$(grep -n '^E2E_VM_LIMIT=\\\${E2E_VM_LIMIT:-0}\$' '$work/live.sh' | cut -d: -f1)
    l=\$(grep -n '^E2E_VM_LIMIT=1200\$' '$work/live.sh' | cut -d: -f1)
    s=\$(grep -n '^# ----- iso-live.sh -----\$' '$work/live.sh' | cut -d: -f1)
    ((d < l && l < s))"
ok "  the script still parses" bash -n "$work/live.sh"
e2e_live_script iso "$work/live-nolimit.sh"
ok "no LIMIT: no line, live-lib.sh's 0 (no limit known)" bash -c "! grep -q '^E2E_VM_LIMIT=[0-9]' '$work/live-nolimit.sh'"
ok "a LIMIT that is not seconds is refused" bash -c "! (source '$E2E/host-lib.sh'; e2e_live_script iso '$work/x.sh' 12m) 2>/dev/null"
ok "iso-x86_64.sh hands the guest the install VM's limit" \
    grep -q '^e2e_live_script iso "\$WORK/www/live.sh" "\$INSTALL_TIMEOUT"$' "$E2E/iso-x86_64.sh"

# --- iso-live.sh ------------------------------------------------------------
L=$E2E/iso-live.sh
# A loop of its own of 300 or more one-second tries could outlive the VM.
long=$(grep -nE 'seq 1 ([3-9][0-9]{2}|[0-9]{4,})' "$L")
ok "iso-live.sh: no wait of 300 s or more outside e2e_wait${long:+ ($long)}" test -z "$long"
ok "iso-live.sh: the stopped install's wait is e2e_wait" grep -q '^if ! e2e_wait 900 stopped_or_gone; then$' "$L"
ok "iso-live.sh: the finished install's wait is e2e_wait" grep -q '^e2e_wait 2400 released_or_gone$' "$L"
# began_since right after each key that begins an install run.
ok "iso-live.sh: Enter on Are you sure must begin a run" \
    grep -Pzq 'runs=\$\(install_runs\)\ntui "E2E-KEYS \{ret\}"\nbegan_since "\$runs" "Enter on Are you sure" installer-9-not-begun\n' "$L"
ok "iso-live.sh: R must begin a run again" \
    grep -Pzq 'runs=\$\(install_runs\)\ntui "E2E-KEYS r"\n(#.*\n|t0=.*\n)*began_since "\$runs" "R on the stopped install" installer-9-r-not-begun\n' "$L"
ok "iso-live.sh: giving up shows the screen, says FAIL, powers off" \
    grep -Pzq 'gave_up\(\) \{\n    tui "E2E-SHOT \$2" 1\n    say "FAIL \$1 \(screen: \$2.png\)"\n    tui_postmortem /root/tui-2.err\n    e2e_finish\n\}' "$L"

printf 'e2e wait: %s passed, %s failed\n' "$PASS" "$FAIL"
((FAIL == 0))
