#!/usr/bin/env bash
# shellcheck shell=bash
# Shared by the x86_64 E2E runners. Most boot the live ISO with script=
# (dualboot-, gpu-, hardware-, iso-, lowmem-, migrate- and
# refuse-x86_64.sh). Sourced; defines functions only.
#
#   e2e_live_script NAME DEST [LIMIT]
#                               live-lib.sh, then NAME-live.sh, as DEST: the
#                               one live.sh the guest's script= fetches;
#                               LIMIT, the runner's time limit for this VM
#                               (s), becomes the guest's E2E_VM_LIMIT, so
#                               its waits end in a FAIL the runner sees
#                               before the limit stops the VM (e2e_wait)
#   e2e_serve DIR LOG           the guest's files over HTTP on port 8000;
#                               returns once the server answers, so no boot
#                               starts before it (stopped at exit); sets
#                               E2E_SCRIPT_ARGS with the URL and digest
#   e2e_time_limit NAME RC LIMIT VAR [LOG]
#                               after `timeout LIMIT qemu…` ended with RC:
#                               when the limit stopped the VM, say so on the
#                               runner's output (and LOG), naming the
#                               variable that sets it
#   e2e_accel                   sets the array accel: KVM with the host's
#                               CPU, AMX left out (see below), or TCG

E2E_LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
E2E_HTTP_PID=''

# Runs 47137406601: on a runner whose CPU has AMX, a guest given
# `-cpu host` logged "XFEATURE_XTILE_DATA: calculated size is 0 bytes, cpu
# state 8192 bytes" on every boot: the KVM/QEMU pair on the runner exposes
# AMX in CPUID without the matching XSAVE size, so the kernel check (no
# kernel error on boot) failed on a fault of the test machine, not of the
# system. The guest gets the host's CPU without AMX instead, the same on
# every runner; nothing Simurvan ships needs AMX.
# shellcheck disable=SC2034 # accel is read by the runner that sources this
e2e_accel() {
    accel=(-accel tcg -cpu max)
    if [[ -w /dev/kvm ]]; then
        local cpu=host
        if grep -qw amx_tile /proc/cpuinfo 2>/dev/null; then
            cpu+=,-amx-tile,-amx-int8,-amx-bf16
            printf '==> this runner'"'"'s CPU has AMX; the guest gets -cpu %s\n' "$cpu"
        fi
        accel=(-accel kvm -cpu "$cpu")
    else
        printf '==> no /dev/kvm: this will be slow\n'
    fi
}

e2e_live_script() {
    local src=$E2E_LIB_DIR/$1-live.sh dest=$2 limit=${3:-}
    [[ -f $src ]] || { printf 'error: no %s\n' "$src" >&2; return 1; }
    [[ -z $limit || $limit =~ ^[0-9]+$ ]] || { printf 'error: the VM limit is seconds, not %s\n' "$limit" >&2; return 1; }
    {
        cat -- "$E2E_LIB_DIR/live-lib.sh"
        [[ -z $limit ]] || printf '\nE2E_VM_LIMIT=%s\n' "$limit"
        printf '\n# ----- %s -----\n' "$1-live.sh"
        cat -- "$src"
    } >"$dest"
    chmod 755 -- "$dest"
}

e2e_serve() {
    local dir=$1 log=$2 digest _
    digest=$(sha256sum <"$dir/live.sh") || return 1
    # shellcheck disable=SC2034 # Read by the runners that source this library.
    E2E_SCRIPT_ARGS="script=http://10.0.2.2:8000/live.sh script_sha256=${digest%% *}"
    python3 -m http.server 8000 --bind 127.0.0.1 --directory "$dir" >"$log" 2>&1 &
    E2E_HTTP_PID=$!
    trap 'kill "$E2E_HTTP_PID" 2>/dev/null || true' EXIT
    # The server is up when it answers for live.sh. A HEAD request, so the
    # log's GET lines are the guest's alone (http.log then says whether
    # the guest ever asked).
    for _ in $(seq 1 100); do
        if curl -fsS -I -o /dev/null --max-time 2 http://127.0.0.1:8000/live.sh 2>/dev/null; then
            printf '==> the test files are served on port 8000 (log: %s)\n' "$log"
            return 0
        fi
        kill -0 "$E2E_HTTP_PID" 2>/dev/null || break
        sleep 0.1
    done
    printf 'error: the HTTP server for the guest did not answer on port 8000: %s\n' "$(tail -n 5 -- "$log" 2>&1)" >&2
    return 1
}

e2e_time_limit() {
    local name=$1 rc=$2 limit=$3 var=$4 log=${5:-}
    ((rc == 124)) || return 0
    local line="E2E: FAIL $name: the VM did not power off within its limit of $limit s ($var)"
    if [[ -n $log ]]; then
        printf '%s\n' "$line" | tee -a "$log"
    else
        printf '%s\n' "$line"
    fi
}
