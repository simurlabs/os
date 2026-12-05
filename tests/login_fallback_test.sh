#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the stand-ins and unit lines
# The login's safety net (ADR 0050): system/usr/share/simurvan/bin/login-fallback
# with stand-ins for systemctl, loginctl and the journal, and the units that
# run it (simurvan-text-login.service, simurvan-login-watch.service, greetd's
# drop-in). Whatever stops the login screen, tty1 ends at a text login that
# says why and how to report it, in a bounded time, and never takes tty1
# from a person who is logged in. The ISO E2E (tests/e2e/gpu-guest.sh, case
# login-fallback) runs the same on a VM with greetd broken, then a greeter
# that hangs.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LF=$ROOT/system/usr/share/simurvan/bin/login-fallback
U=$ROOT/system/usr/lib/systemd/system
TEXT=$U/simurvan-text-login.service
WATCH=$U/simurvan-login-watch.service
DROPIN=$U/greetd.service.d/simurvan.conf
GREETER=$ROOT/system/usr/share/simurvan/bin/greeter
DOCTOR=$ROOT/crates/simurvan-doctor/src/graphics.rs
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
# systemctl: greetd's state from GREETD (active), its Result from RESULT;
# every call kept.
cat >"$bin/systemctl" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/systemctl"
case $* in
    "is-active --quiet greetd.service") [[ ${GREETD:-active} == active ]] ;;
    "show greetd.service -p Result --value") echo "${RESULT:-start-limit-hit}" ;;
    *) exit 0 ;;
esac
S
# loginctl: the sessions in SESSIONS ("ID:CLASS ...").
cat >"$bin/loginctl" <<'S'
#!/usr/bin/env bash
case $1 in
    list-sessions) for s in ${SESSIONS:-}; do echo "${s%%:*} 1000 someone seat0 tty1"; done ;;
    show-session) for s in ${SESSIONS:-}; do [[ ${s%%:*} == "$2" ]] && echo "${s#*:}"; done ;;
esac
S
cat >"$bin/journal" <<'S'
#!/usr/bin/env bash
tag= prio=
while (($#)); do
    case $1 in -t) tag=$2; shift 2 ;; -p) prio=$2; shift 2 ;; *) shift ;; esac
done
while IFS= read -r l; do echo "$tag/$prio: $l" >>"$WORK/journal"; done
S
printf '#!/bin/sh\necho "virtio-pci 0x1af4:0x1050"\n' >"$bin/client-env"
chmod +x "$bin"/*

L() { # L [VAR=value...] ARGS...: login-fallback with the stand-ins
    local vars=()
    while [[ ${1:-} == *=* ]]; do vars+=("$1"); shift; done
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" SIMURVAN_LOGIN_RUN="$work/run" SIMURVAN_JOURNAL=journal \
        SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" "${vars[@]}" bash "$LF" "$@"
}
fresh() { rm -rf -- "$work/run" "$work/systemctl" "$work/journal"; }

# ---- the note: what a text login shows above its prompt
n=$(L note "nothing was drawn")
check "the note says what happened" grep -q '^Simurvan could not start its graphical login on this screen' <<<"$n"
check "why, with the GPU" grep -qxF 'Why: nothing was drawn (GPU: virtio-pci 0x1af4:0x1050)' <<<"$n"
check "how to report it, in one line" grep -qxF 'Report it: log in, run simurvan doctor, send to github.com/simurlabs/os/issues' <<<"$n"
check "the address is doctor's" grep -qF 'const REPORT_URL: &str = "https://github.com/simurlabs/os/issues";' "$DOCTOR"
fits() { ! grep -v '^Why: ' <<<"$n" | grep -q '.\{81\}'; }
check "every line but the reason fits 80 columns (an old machine's console)" fits
check "no backslash, which agetty's issue file would expand" bash -c '! grep -qF "\\" <<<"$1"' _ "$n"
check "no reason: usage, exit 2" bash -c '"$@" >/dev/null 2>&1; test $? -eq 2' _ env -i PATH=/usr/bin:/bin bash "$LF"

# ---- the record: this boot's login, for the watch and doctor
fresh
L record graphical
check "a graphical login is recorded with the GPU" test "$(cat "$work/run/state")" = $'login\tgraphical\ngpu\tvirtio-pci 0x1af4:0x1050'
L record text "Hyprland exited with 134"
check "a text login with its reason" test "$(cat "$work/run/state")" = $'login\ttext\nreason\tHyprland exited with 134\ngpu\tvirtio-pci 0x1af4:0x1050'
check "never half a file: no temporary left" test ! -e "$work/run/.state.tmp"
mkdir -p "$work/ro" && chmod 555 "$work/ro"
check "a directory it cannot write: it says so by its exit, nothing else" \
    bash -c '! env -i PATH=/usr/bin:/bin SIMURVAN_LOGIN_RUN="$1/ro/run" SIMURVAN_CLIENT_ENV_CMD=true bash "$2" record graphical 2>/dev/null' _ "$work" "$LF"
chmod 755 "$work/ro"

# ---- the watch: the login screen within its deadline, or the text login
fresh
mkdir -p "$work/run" && printf 'login\tgraphical\n' >"$work/run/state"
t0=$SECONDS
L SIMURVAN_LOGIN_DEADLINE=5 watch
check "a login on the screen: the watch ends at once" test $((SECONDS - t0)) -le 1
check "and starts nothing" test ! -e "$work/systemctl"

fresh
t0=$SECONDS
L SIMURVAN_LOGIN_DEADLINE=2 watch
check "nothing by the deadline: it waits the deadline, no more ($((SECONDS - t0)) s)" test $((SECONDS - t0)) -ge 2 -a $((SECONDS - t0)) -le 4
check "then the text login takes tty1, without waiting on it" grep -qx 'start --no-block simurvan-text-login.service' "$work/systemctl"
check "with its reason for the screen" test "$(cat "$work/run/reason")" = "the login screen did not come up within 2 s"
check "and the journal says so, naming the GPU" grep -qx 'simurvan-login/warning: the login screen did not come up within 2 s (GPU: virtio-pci 0x1af4:0x1050); the text login takes tty1' "$work/journal"

fresh
(sleep 1 && mkdir -p "$work/run" && printf 'login\ttext\n' >"$work/run/state") &
L SIMURVAN_LOGIN_DEADLINE=4 watch
wait
check "the greeter's own text login counts as a login" bash -c '! grep -q simurvan-text-login "$1/systemctl" 2>/dev/null' _ "$work"

fresh
L SIMURVAN_LOGIN_DEADLINE=1 GREETD=failed watch
check "greetd gone (failed: its OnFailure= is the text login): nothing started" bash -c '! grep -q "^start" "$1/systemctl"' _ "$work"
fresh
L SIMURVAN_LOGIN_DEADLINE=1 SESSIONS="c1:greeter 3:user" watch
check "someone logged in: tty1 is never taken from them" bash -c '! grep -q "^start" "$1/systemctl"' _ "$work"
check "... and it says so" grep -q 'someone is logged in: tty1 is left alone' "$work/journal"
fresh
L SIMURVAN_LOGIN_DEADLINE=1 SESSIONS="c1:greeter" watch
check "only the greeter's session: the text login" grep -qx 'start --no-block simurvan-text-login.service' "$work/systemctl"

# ---- issue: the text login service's screen
fresh
mkdir -p "$work/run" && echo "the login screen did not come up within 90 s" >"$work/run/reason"
L issue
check "the watch's reason goes on the screen" grep -qxF 'Why: the login screen did not come up within 90 s (GPU: virtio-pci 0x1af4:0x1050)' "$work/run/text-login.issue"
check "and in the record, for doctor" grep -qx $'reason\tthe login screen did not come up within 90 s' "$work/run/state"
check "recorded as a text login" grep -qx $'login\ttext' "$work/run/state"
fresh
L RESULT=start-limit-hit issue
check "greetd failed: its own result is the reason" grep -qxF 'Why: the login service (greetd) stopped: start-limit-hit (GPU: virtio-pci 0x1af4:0x1050)' "$work/run/text-login.issue"
check "... and the journal says so" grep -q '^simurvan-login/warning: text login on tty1: the login service (greetd) stopped: start-limit-hit' "$work/journal"

# ---- the units, as systemd reads them
key() { grep -qxF -- "$2" "$1"; }
check "the text login stops greetd (and any getty on tty1)" key "$TEXT" 'Conflicts=greetd.service getty@tty1.service'
check "it writes its screen first, never failing for it" key "$TEXT" 'ExecStartPre=-/usr/share/simurvan/bin/login-fallback issue'
issue_path=$(grep -oP '^ExecStart=-/sbin/agetty --issue-file \K\S+' "$TEXT")
check "agetty shows the file login-fallback writes" test "$issue_path" = /run/simurvan/login/text-login.issue
check "... which is where issue writes it" grep -qF '"$RUN/text-login.issue"' "$LF"
check "and login-fallback's directory is that one" grep -qF 'RUN=${SIMURVAN_LOGIN_RUN:-/run/simurvan/login}' "$LF"
check "on tty1" key "$TEXT" 'TTYPath=/dev/tty1'
# ADR 0049: the boot screen and greetd leave tty1 in graphics mode, where
# the console draws nothing. systemd's TTYReset= sets text mode
# (terminal_reset_ioctl: KDSETMODE KD_TEXT).
check "in text mode (TTYReset=), cleared, from a clean VT" bash -c 'grep -qx TTYReset=yes "$1" && grep -qx TTYVHangup=yes "$1" && grep -qx TTYVTDisallocate=yes "$1"' _ "$TEXT"
check "a login after every logout" key "$TEXT" 'Restart=always'
check "the watch waits without holding up the boot (Type=exec)" key "$WATCH" 'Type=exec'
check "the watch runs login-fallback watch" key "$WATCH" 'ExecStart=/usr/share/simurvan/bin/login-fallback watch'
check "the watch comes after greetd" key "$WATCH" 'After=greetd.service'
check "greetd's failure starts the text login" key "$DROPIN" 'OnFailure=simurvan-text-login.service'
check "greetd's own restarts don't fire OnFailure= (only giving up does)" key "$DROPIN" 'RestartMode=direct'
check "greetd brings the watch" key "$DROPIN" 'Wants=simurvan-login-watch.service'
check "greetd makes the record's directory, the greeter's" key "$DROPIN" 'ExecStartPre=-/usr/bin/install -d -o greeter -g greeter -m 0755 /run/simurvan/login'
check "the watch's deadline is the 90 s its unit and ADR 0050 say" bash -c 'grep -qF "DEADLINE=\${SIMURVAN_LOGIN_DEADLINE:-90}" "$1" && grep -q "within 90 s" "$2"' _ "$LF" "$WATCH"
# The greeter's own wait (20 s), plus stopping a Hyprland (5 s, then 5 s
# after SIGKILL), plus a retry's start, stay well inside the deadline.
gw=$(grep -oP 'WAIT=\$\{SIMURVAN_GREETER_WAIT:-\K[0-9]+' "$GREETER")
check "the greeter's own watchdog ($gw s) ends well inside the deadline" test $((gw + 10 + 30)) -le 90
check "the greeter records its logins through login-fallback" bash -c 'grep -q "record graphical" "$1" && grep -q "record text" "$1"' _ "$GREETER"

echo "login fallback: $PASS passed, $FAIL failed"
((FAIL == 0))
