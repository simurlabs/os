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
#   the install began after each key that begins one;
# - no key reaches a console before the installer's interface reads keys
#   there (ADR 0153): e2e_tui_count/e2e_tui_up read its log line, and each
#   start of the installer in iso-live.sh (on_vt) returns only once that
#   line names its console, or ends the run with a FAIL, nothing typed.
#   ISO E2E run 49190381809, attempt 2: the Enter sent 6 s after a start
#   was thrown away with what the installer discards as typed ahead.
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

# --- the installer's interface reads keys before any is sent (ADR 0153) --
up_line() { printf '[%4ss] the interface reads keys on /dev/%s (%s s after the installer started)\n' "$1" "$2" "$3"; }
{
    up_line 0 tty2 2.0
    printf '[   3s] === install begins\n'
    printf '[   9s]       ./the interface reads keys on /dev/tty2 (a file of that name)\n'
    up_line 0 tty3 1.0
    up_line 0 tty2 4.5
} >"$work/install.log"
count() { bash -c 'source "$1"; E2E_INSTALL_LOG=$2; e2e_tui_count "$3"' _ "$E2E/live-lib.sh" "$@"; }
ok "e2e_tui_count: only its console's lines, at the start of a line" is "$(count "$work/install.log" tty2)" 2
ok "  another console's are its own" is "$(count "$work/install.log" tty3)" 1
ok "  no log yet: 0" is "$(count "$work/no-such.log" tty2)" 0
ok "e2e_tui_up: not before a new line" bash -c 'source "$1"; E2E_INSTALL_LOG=$2; ! e2e_tui_up tty2 2' _ "$E2E/live-lib.sh" "$work/install.log"
ok "  a line of this run counts" bash -c 'source "$1"; E2E_INSTALL_LOG=$2; e2e_tui_up tty2 1' _ "$E2E/live-lib.sh" "$work/install.log"

# Each start of the installer in iso-live.sh with the line after it, run
# as written, on a stand-in clock (each sleep moves it on, no time
# passes) and a stand-in installer: it comes up UP s after its start (or
# never: -), or ends at END s (or never: -). Prints what happened, in
# order: "UP" when its line is in the log, the runner's lines, FAIL ...
fn_of() { awk -v f="$1" '$0 ~ "^"f"\\(\\) \\{" {p = 1} p {print} p && /^\}/ {p = 0}' "$L"; }
{
    for f in tui on_vt tui_up_or_ended on_tty2 cut_note; do fn_of "$f"; done
    grep -E '^TUI_UP_SECS=' "$L"
} >"$work/iso-fns.sh"
mapfile -t starts < <(awk '/^ *on_(vt [0-9]|tty2) / {s = $0; next} s && /^ *tui / {sub(/^ +/, "", s); sub(/^ +/, ""); print s "\n" $0; s = ""}' "$L" | paste -d';' - -)
ok "iso-live.sh: every start of the installer is followed by what it types or shows (4)" is "${#starts[@]}" 4
start_case() { # start_case "ON_VT_LINE;TUI_LINE" UP END
    bash -c '
        work=$1 lib=$2 fns=$3 pair=$4 up_at=$5 end_at=$6
        E2E_UPTIME=$work/clock
        printf "500.00 1.00\n" >"$E2E_UPTIME"
        # shellcheck source=tests/e2e/live-lib.sh
        source "$lib"
        E2E_VM_LIMIT=1200 E2E_INSTALL_LOG=$work/run.log B=http://runner
        printf "[   0s] the interface reads keys on /dev/tty2 (3.0 s after the installer started)\n[   0s] the interface reads keys on /dev/tty3 (3.0 s after the installer started)\n" >"$E2E_INSTALL_LOG"
        say() { printf "%s\n" "$*"; }
        tui_postmortem() { echo POSTMORTEM; }
        e2e_finish() { echo POWEROFF; exit 0; }
        curl() { return 0; }
        t0=500 tty= err=
        openvt() { :; }
        installer() {
            local t=$(($(e2e_uptime) - t0))
            if [[ $up_at != - && ! -e $work/came-up ]] && ((t >= up_at)); then
                : >"$work/came-up"
                printf "[   0s] the interface reads keys on /dev/%s (%s.0 s after the installer started)\n" "$tty" "$t" >>"$E2E_INSTALL_LOG"
                echo UP
            fi
            if [[ $end_at != - && -n $err ]] && ((t >= end_at)); then echo "installer exit status 1" >>"$err"; fi
        }
        sleep() { local s=${1%.*}; ((s < 1)) && s=1; printf "%s.00 1.00\n" $(($(e2e_uptime) + s)) >"$E2E_UPTIME"; installer; }
        # shellcheck disable=SC1090
        source "$fns"
        start=${pair%%;*} next=${pair#*;}
        start=${start//\/root\//$work/}
        [[ $start == on_tty2* ]] && tty=tty2 || tty=tty${start#on_vt }
        tty=${tty%% *}
        err=$(awk "{print \$2}" <<<"${start#on_vt }")
        [[ $start == on_tty2* ]] && err=$(awk "{print \$2}" <<<"$start")
        eval "$start"
        eval "$next"
        echo "AT $(($(e2e_uptime) - t0))"
    ' _ "$work" "$E2E/live-lib.sh" "$work/iso-fns.sh" "$@"
    rm -f -- "$work/came-up" "$work/run.log" "$work"/tui-*.err
}
for pair in "${starts[@]}"; do
    what=${pair#*;}
    # An installer as slow to come up as in run 49190381809: the first
    # key or screen waits for it, whatever pause the line names.
    out=$(start_case "$pair" 9 - | tr '\n' '|')
    ok "${pair%%;*}: $what only after the interface reads keys (up at 9 s)" \
        grep -qE '^UP\|E2E-(KEYS|SHOT) ' <<<"$out"
    # One that ends first: a FAIL that says so, the screen, the power-off, no key.
    out=$(start_case "$pair" - 4 | tr '\n' '|')
    ok "${pair%%;*}: an installer that ends first: FAIL, screen, power-off, nothing typed" \
        grep -qE '^E2E-SHOT installer-tty[23]-not-up\|FAIL the installer on tty[23] ended before it read a key; nothing was typed .*\|POSTMORTEM\|POWEROFF\|$' <<<"$out"
done
# One that never comes up: a bounded wait (TUI_UP_SECS), then the FAIL.
out=$(start_case "${starts[2]}" - - | tr '\n' '|')
ok "an installer that never reads keys: FAIL after TUI_UP_SECS, nothing typed" \
    grep -qE '^E2E-SHOT installer-tty2-not-up\|FAIL the installer on tty2 did not read keys within 120 s; nothing was typed .*\|POSTMORTEM\|POWEROFF\|$' <<<"$out"
ok "refuse-live.sh: Welcome's first key waits for the interface too" \
    grep -Pzq 'up=\$\(e2e_tui_count tty2\)\n.*openvt -c 2 .*\n.*simurvan-installer.*&\nif ! e2e_wait 120 e2e_tui_up tty2 "\$up"; then\n' "$E2E/refuse-live.sh"

printf 'e2e wait: %s passed, %s failed\n' "$PASS" "$FAIL"
((FAIL == 0))
