#!/usr/bin/env bash
# How the live ISO fetches and runs its script= (iso/profile/airootfs/root/
# .automated_script.sh): every failed try logged, on the console and the
# serial consoles named on the command line; a server not up yet waited
# for within a bound; an HTTP error not retried; a script that never
# arrives said so and not run. Then the E2E's own helpers: the guest's
# e2e_fetch and e2e_finish (tests/e2e/live-lib.sh: tee drained before the
# power-off, and the script stops there) and the runner's
# (tests/e2e/host-lib.sh: live.sh served only once the server answers;
# the message when a VM hits its time limit).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
AS=$ROOT/iso/profile/airootfs/root/.automated_script.sh
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
has() { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }

work=$(mktemp -d)
http_pid=''
trap '[[ -n $http_pid ]] && kill "$http_pid" 2>/dev/null; rm -rf -- "$work"' EXIT
mkdir -p "$work/bin" "$work/dev"
# Stand-ins: systemctl says the network is online unless $work/offline
# exists; curl takes its answers from $work/curl-plan (one exit status a
# line, consumed in order; 0 writes a script that prints RAN).
cat >"$work/bin/systemctl" <<'S'
#!/usr/bin/env bash
# `systemctl start network-online.target` returns once the network is
# online; offline, it never returns (the script's own limit stops it).
[[ $* == "start network-online.target" ]] || exit 1
echo started >>"$WORK/online-started"
[[ -e $WORK/offline ]] && sleep 30
exit 0
S
cat >"$work/bin/curl" <<'S'
#!/usr/bin/env bash
out='' url=${!#}
while (($#)); do [[ $1 == -o ]] && { out=$2; shift; }; shift; done
echo "$url" >>"$WORK/asked"
rc=$(head -n1 "$WORK/curl-plan"); sed -i 1d "$WORK/curl-plan"
case ${rc:-7} in
0) printf '#!/usr/bin/env bash\necho RAN\n' >"$out"; exit 0 ;;
7) echo "curl: (7) Failed to connect to 10.0.2.2 port 8000: Couldn't connect to server" >&2; exit 7 ;;
22) echo "curl: (22) The requested URL returned error: 404" >&2; exit 22 ;;
*) exit "$rc" ;;
esac
S
cat >"$work/bin/ip" <<'S'
#!/usr/bin/env bash
[[ $* == *address* ]] && echo "ens3 UP 10.0.2.15/24"
exit 0
S
chmod +x "$work/bin/"*

# run CMDLINE CURL-RESULTS...: the script with this command line; its
# console in $work/out, the serial console in $work/dev/ttyS0.
run() {
    printf '%s\n' "$1" >"$work/cmdline"
    shift
    printf '%s\n' "$@" >"$work/curl-plan"
    rm -f -- "$work/asked" "$work/dev/ttyS0"
    : >"$work/dev/ttyS0"
    WORK=$work PATH=$work/bin:$PATH SIMURVAN_CMDLINE=$work/cmdline SIMURVAN_DEV=$work/dev \
        SIMURVAN_SCRIPT_DEST=$work/startup SIMURVAN_SCRIPT_TRIES=${TRIES:-5} SIMURVAN_SCRIPT_PAUSE=0 \
        SIMURVAN_ONLINE_WAIT=${ONLINE_WAIT:-2} bash "$AS" >"$work/out" 2>&1
}
asked() { local n=0; [[ -e $work/asked ]] && n=$(wc -l <"$work/asked"); ((n == $1)); }

U=https://10.0.2.2:8000/live.sh
# Each run starts a new boot (no script fetched yet) unless it says not.
new_boot() { rm -f -- "$work/startup"; }
run "quiet splash" 0
check "no script=: nothing asked, nothing printed" test ! -s "$work/out" -a ! -e "$work/asked"

new_boot
run "archisobasedir=arch script=$U console=ttyS0,115200" 7 7 0
check "a server not up yet: tried again until it answers" asked 3
check "…each failed try logged with curl's status and message" has "$work/out" "try 1 of 5 failed: curl 7: curl: (7) Failed to connect"
check "…and the network's state" has "$work/out" "addresses: ens3 UP 10.0.2.15/24"
check "…the second too" has "$work/out" "try 2 of 5 failed: curl 7"
check "…then the script runs" has "$work/out" "RAN"
check "…after network-online.target was started (nothing else pulls it in)" test -s "$work/online-started"
check "…its log is on the serial console as well" has "$work/dev/ttyS0" "try 1 of 5 failed: curl 7"
check "…which says it runs it" has "$work/dev/ttyS0" "running $U"

run "script=$U console=ttyS0,115200" 0
check "once per boot: a second login runs nothing again" asked 0

# A serial write cut off (systemd hangs the tty up when serial-getty
# starts): /dev/full stands in for a tty whose writes fail, then it
# becomes writable again.
serial_run() { # serial_run RETRIES: one boot, ttyS0 failing at first
    new_boot
    printf 'script=%s console=ttyS0,115200\n' "$U" >"$work/cmdline"
    printf '0\n' >"$work/curl-plan"
    rm -f -- "$work/asked" "$work/dev/ttyS0"
    ln -s /dev/full "$work/dev/ttyS0"
    WORK=$work PATH=$work/bin:$PATH SIMURVAN_CMDLINE=$work/cmdline SIMURVAN_DEV=$work/dev \
        SIMURVAN_SCRIPT_DEST=$work/startup SIMURVAN_SCRIPT_TRIES=5 SIMURVAN_SCRIPT_PAUSE=0 \
        SIMURVAN_ONLINE_WAIT=2 SIMURVAN_SERIAL_RETRIES=$1 SIMURVAN_SERIAL_PAUSE=0.1 \
        bash "$AS" >"$work/out" 2>&1
}
if [[ -w /dev/full ]]; then
    (sleep 0.5; rm -f -- "$work/dev/ttyS0"; : >"$work/dev/ttyS0") &
    swap=$!
    serial_run 40
    wait "$swap"
    check "a serial write that fails is made again: the running line reaches it whole" has "$work/dev/ttyS0" "simurvan script=: running $U"
    check "…and the script ran" has "$work/out" "RAN"
    start=$SECONDS
    serial_run 2
    check "a serial console that never takes a write: bounded, the script still runs" has "$work/out" "RAN"
    check "…within the bound" test $((SECONDS - start)) -lt 10
    rm -f -- "$work/dev/ttyS0"
fi

rm -f -- "$work/startup"
run "script=$U console=ttyS0,115200" 22
check "an HTTP error is not retried" asked 1
check "…it is said, on the serial console" has "$work/dev/ttyS0" "FAILED: could not download $U; nothing was run"
check "…and nothing runs" hasnt "$work/out" "RAN"
st=0
printf 'script=%s\n' "$U" >"$work/cmdline"
printf '22\n' >"$work/curl-plan"
WORK=$work PATH=$work/bin:$PATH SIMURVAN_CMDLINE=$work/cmdline SIMURVAN_DEV=$work/dev SIMURVAN_SCRIPT_DEST=$work/startup2 \
    bash "$AS" >/dev/null 2>&1 || st=$?
check "…and the script's status is a failure" test "$st" -ne 0

new_boot
TRIES=3 run "script=$U console=ttyS0" 7 7 7 7 7
check "a server that never answers: tries are bounded" asked 3
check "…the last one says so" has "$work/out" "FAILED: could not download $U; nothing was run"
check "…and no script is left behind" test ! -e "$work/startup"

: >"$work/offline"
new_boot
ONLINE_WAIT=1 run "script=$U" 0
rm -f -- "$work/offline"
check "the network never online: the wait is bounded and logged" has "$work/out" "the network is not online after 1 s; trying anyway"
check "…then it still tries" has "$work/out" "RAN"

printf '#!/usr/bin/env bash\necho LOCAL\n' >"$work/local.sh"
new_boot
run "script=$work/local.sh" 
check "a path: copied and run" has "$work/out" "LOCAL"
new_boot
run "script=$work/missing.sh"
check "a path that is not there: said" has "$work/out" "FAILED: cannot read $work/missing.sh"

for scheme in http ftp tftp; do
    new_boot
    run "script=$scheme://10.0.2.2:8000/live.sh" 0
    check "$scheme without a digest does not make a request" asked 0
    check "…explains why" has "$work/out" "cleartext startup scripts require script_sha256"
done
run "script=$U script_sha256=invalid" 0
check "a malformed digest is rejected before fetching" asked 0
check "…explains why" has "$work/out" "invalid script_sha256"

# With real curl and a real server that starts late (the runner's server
# not up when the guest first asks).
if command -v curl >/dev/null && command -v python3 >/dev/null; then
    port=$((20000 + RANDOM % 20000))
    mkdir -p "$work/www"
    printf '#!/usr/bin/env bash\necho REAL-RAN\n' >"$work/www/live.sh"
    (sleep 2; exec python3 -m http.server "$port" --bind 127.0.0.1 --directory "$work/www") >/dev/null 2>&1 &
    http_pid=$!
    url="http://127.0.0.1:$port/live.sh"
    digest=$(sha256sum <"$work/www/live.sh")
    printf 'script=%s script_sha256=%s\n' "$url" "${digest%% *}" >"$work/cmdline"
    new_boot
    WORK=$work PATH=$work/bin-real:$PATH SIMURVAN_CMDLINE=$work/cmdline SIMURVAN_DEV=$work/dev \
        SIMURVAN_SCRIPT_DEST=$work/startup SIMURVAN_SCRIPT_TRIES=20 SIMURVAN_SCRIPT_PAUSE=0.5 \
        SIMURVAN_ONLINE_WAIT=0 bash "$AS" >"$work/out" 2>&1
    check "real curl, a server that starts late: refused tries logged" has "$work/out" "failed: curl 7"
    check "…the script with a matching digest ran" has "$work/out" "REAL-RAN"

    printf 'script=%s script_sha256=%064d\n' "$url" 0 >"$work/cmdline"
    new_boot
    st=0
    SIMURVAN_CMDLINE=$work/cmdline SIMURVAN_DEV=$work/dev SIMURVAN_SCRIPT_DEST=$work/startup \
        SIMURVAN_SCRIPT_TRIES=1 SIMURVAN_ONLINE_WAIT=0 bash "$AS" >"$work/out" 2>&1 || st=$?
    check "a wrong digest returns failure" test "$st" -ne 0
    check "…reports verification failure" has "$work/out" "could not verify script_sha256"
    check "…leaves no script behind" test ! -e "$work/startup"
    check "…and the script did not run" hasnt "$work/out" "REAL-RAN"
    kill "$http_pid" 2>/dev/null
    wait "$http_pid" 2>/dev/null
    http_pid=''
fi

# --- the guest's helpers (live-lib.sh) ---
LIB=$ROOT/tests/e2e/live-lib.sh
cat >"$work/bin/poweroff" <<'S'
#!/usr/bin/env bash
echo poweroff >>"$WORK/powered"
S
cat >"$work/bin/systemctl" <<'S'
#!/usr/bin/env bash
[[ $1 == poweroff ]] && echo "systemctl poweroff" >>"$WORK/powered"
exit 0
S
chmod +x "$work/bin/poweroff" "$work/bin/systemctl"
# The serial port is a slow file here: tee's last lines must still reach
# it before the power-off, and nothing after e2e_finish runs.
cat >"$work/guest.sh" <<S
source "$LIB"
exec > >(while IFS= read -r l; do sleep 0.02; printf '%s\n' "\$l"; done >>"$work/serial") 2>&1
E2E_TEE_PID=\$!
for i in \$(seq 1 40); do echo "line \$i"; done
echo "TEST-DONE"
e2e_finish
echo "AFTER-FINISH"
S
rm -f -- "$work/serial" "$work/powered"
WORK=$work PATH=$work/bin:$PATH bash "$work/guest.sh"
check "e2e_finish: every line reached the serial log before the power-off" has "$work/serial" "TEST-DONE"
check "…the power-off was asked for" has "$work/powered" "systemctl poweroff"
check "…and the script stopped there" hasnt "$work/serial" "AFTER-FINISH"

cat >"$work/fetch.sh" <<S
source "$LIB"
e2e_fetch "\$1" "\$2" 3
S
printf '7\n0\n' >"$work/curl-plan"
rm -f -- "$work/asked"
WORK=$work PATH=$work/bin:$PATH bash "$work/fetch.sh" "$U" "$work/got" >"$work/out" 2>&1
fst=$?
check "e2e_fetch: a failed try is logged, then it gets the file" test "$fst" -eq 0 -a -s "$work/got"
check "…its line names the URL and the try" has "$work/out" "E2E-FETCH: $U try 1 of 3 failed (curl 7"
printf '22\n' >"$work/curl-plan"
rm -f -- "$work/asked"
WORK=$work PATH=$work/bin:$PATH bash "$work/fetch.sh" "$U" "$work/got" >"$work/out" 2>&1
fst=$?
check "e2e_fetch: an HTTP error fails at once" test "$fst" -ne 0
check "…after one try" asked 1

# --- the runner's helpers (host-lib.sh) ---
(
    # shellcheck source=tests/e2e/host-lib.sh
    source "$ROOT/tests/e2e/host-lib.sh"
    mkdir -p "$work/serve"
    e2e_live_script refuse "$work/serve/live.sh"
    head -n1 "$work/serve/live.sh" | grep -qx '#!/usr/bin/env bash' || exit 11
    grep -q '^e2e_finish() {' "$work/serve/live.sh" || exit 12
    grep -q '^e2e_serial$' "$work/serve/live.sh" || exit 13
    bash -n "$work/serve/live.sh" || exit 14
    e2e_time_limit boot1 0 300 X_TIMEOUT | grep -q . && exit 15
    e2e_time_limit boot1 124 300 X_TIMEOUT "$work/limit.log" >/dev/null
    grep -qx 'E2E: FAIL boot1: the VM did not power off within its limit of 300 s (X_TIMEOUT)' "$work/limit.log" || exit 16
    exit 0
)
check "host-lib: live.sh is live-lib.sh then the test's script, valid bash; the time-limit line" test $? -eq 0
# A live script ends every path through e2e_finish: no poweroff of its
# own outside a comment.
uses_finish() {
    grep -q '^e2e_serial' "$1" || return 1
    ! grep -v '^ *#' "$1" | sed 's/ #.*//' | grep -qE '(^|[;{[:space:]])(systemctl )?poweroff($|[;}[:space:]])'
}
uses_serve() { grep -q 'e2e_serve ' "$1" && grep -q 'e2e_time_limit ' "$1" && ! grep -q 'http.server' "$1"; }
for n in dual gpu iso lowmem migrate refuse; do
    check "$n-live.sh starts with e2e_serial and ends no boot with a bare poweroff" uses_finish "$ROOT/tests/e2e/$n-live.sh"
done
for n in dualboot gpu iso lowmem migrate refuse; do
    check "$n-x86_64.sh serves through e2e_serve and names its time limit" uses_serve "$ROOT/tests/e2e/$n-x86_64.sh"
done

printf 'live script: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
