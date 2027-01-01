#!/usr/bin/env bash
# Memory pressure, measured on a real desktop (ADR 0394): an app that keeps
# taking memory it cannot give back (random bytes, which zram cannot
# compress) is started where apps run, in a scope under the person's
# app.slice, and the desktop is asked something the whole time.
#
#   pressure.sh USER [LIMIT_S]
#
# Run as root on a machine where USER is logged in to Hyprland. It prints
# one line:
#
#   PRESSURE p_kill=MS p_killer=oomd|kernel|none p_desktop=alive|lost
#            p_idle_p50=MS p_idle_max=MS p_lat_p50=MS p_lat_p95=MS
#            p_lat_max=MS p_stalls=N p_samples=N p_peak_mb=MB
#            idle_shell_mb=MB idle_hypr_mb=MB idle_used_mb=MB
#            idle_desk_mb=MB p_probe_stall_ms=MS p_desk_stall_ms=MS
#
#   p_kill      the app started -> the app gone (ms); LIMIT_S*1000 when it
#               was still there at the limit (and then stopped by this
#               script: p_killer=none)
#   p_killer    who stopped it: systemd-oomd (its journal names the
#               scope), the kernel's OOM killer (its "Killed process" for
#               the app), or nobody within LIMIT_S
#   p_desktop   alive when Hyprland and the shell are the same processes
#               after as before (neither was stopped nor restarted)
#   p_idle_*    `hyprctl version` round trips before the app (ms)
#   idle_*_mb   memory at idle, before the app (ADR 0396): the shell's and
#               Hyprland's resident memory (VmRSS), and the machine's used
#               memory (MemTotal less MemAvailable); - when not readable
#   p_lat_*     the same round trips while the app ran (ms): what a
#               person waits for when the desktop is asked anything. A
#               round trip that failed or took 10 s counts as 10000 ms
#               (a lower bound), never dropped
#   p_stalls    how many of them failed or took 10 s
#   p_peak_mb   the most memory the app's scope was seen holding
#               (memory.peak, read between round trips: a lower bound, the
#               scope may be gone before a last read)
#   idle_desk_mb   memory the desktop's cgroup (Hyprland's: the login
#               session) holds at idle (memory.current, page cache
#               included), what its memory floor is measured against
#   p_*_stall_ms   who waited on memory while the app ran (ADR 0406): the
#               growth of a cgroup's memory stall ("some" in its
#               memory.pressure: time any of its tasks waited on memory)
#               from the app's start to the end of its run (read before
#               the app is stopped or its killer looked up), for this
#               script's own cgroup (probe: where each round trip starts,
#               a system service) and the desktop's; - when not readable
#
# The same script runs on any systemd machine with Hyprland: the app goes
# into the person's app.slice the standard way (systemd-run --user
# --scope), whatever that system then does with it. It never sleeps: each
# sample is one round trip, back to back. It powers nothing off.
set -uo pipefail

# The app (ADR 0402): one awk that keeps every line of random bytes it
# reads (memory zram cannot shrink), as fast as the kernel hands them out,
# from SOURCE ($1, /dev/urandom when none). Run as bash -c "$PRESSURE_APP"
# app [SOURCE]. When the source ends (tests only) it prints what it holds,
# kept_kb=KB (its VmRSS). Before, a bash loop took about 10 MB a second and
# never built pressure within the limit (bench run 52997763689: about
# 1.5 GB in 120 s, stopped by nobody, on both sides).
# shellcheck disable=SC2016  # the app's own script, expanded by its bash
PRESSURE_APP='exec awk '\''{ kept[NR] = $0 } END { while ((getline l < "/proc/self/status") > 0) if (l ~ /^VmRSS:/) { split(l, f, " "); print "kept_kb=" f[2] } }'\'' "${1:-/dev/urandom}"'

# pct P VALUES...: the P-th percentile (nearest rank) of VALUES; - for none.
pct() {
    local p=$1
    shift
    (($# > 0)) || { echo -; return; }
    printf '%s\n' "$@" | sort -n | awk -v p="$p" '{ v[NR] = $1 } END { r = int((p * NR + 99) / 100); if (r < 1) r = 1; print v[r] }'
}
# most VALUES...: the largest; - for none.
most() { (($# > 0)) && printf '%s\n' "$@" | sort -n | tail -n 1 || echo -; }
# killer UNIT: who stopped the app, from this boot's journal: systemd-oomd
# names the scope it stopped; the kernel's oom-kill line names the task's
# cgroup (task_memcg=...UNIT.scope,task=...).
killer() {
    if grep -qF -- "$1" < <(journalctl -b -q --no-pager -o cat -u systemd-oomd.service 2>/dev/null); then
        echo oomd
    elif grep -qF -- "$1.scope,task=" < <(journalctl -b -k -q --no-pager -o cat 2>/dev/null); then
        echo kernel
    else
        echo none
    fi
}
# rss_mb PID: PID's resident memory in MB (VmRSS), or - for none.
rss_mb() {
    local kb
    [[ -n ${1:-} ]] || { echo -; return; }
    kb=$(awk '$1 == "VmRSS:" { print $2 }' "${PROC:-/proc}/$1/status" 2>/dev/null)
    [[ $kb =~ ^[0-9]+$ ]] && echo $((kb / 1024)) || echo -
}
# used_mb: the machine's used memory in MB (MemTotal less MemAvailable).
used_mb() {
    awk '$1 == "MemTotal:" { t = $2 } $1 == "MemAvailable:" { a = $2 }
         END { if (t && a != "") print int((t - a) / 1024); else print "-" }' "${MEMINFO:-/proc/meminfo}" 2>/dev/null || echo -
}
# cg_of PID: PID's cgroup directory (cgroup v2), or nothing.
cg_of() {
    local p
    p=$(sed -n 's/^0:://p' "${PROC:-/proc}/$1/cgroup" 2>/dev/null)
    [[ -n $p ]] && echo "${CGROOT:-/sys/fs/cgroup}$p"
}
# stall_us CGDIR: the cgroup's memory stall so far in µs (the total of
# "some" in its memory.pressure), or nothing.
stall_us() {
    awk '$1 == "some" { for (i = 2; i <= NF; i++) if ($i ~ /^total=[0-9]+$/) print substr($i, 7) }' \
        "$1/memory.pressure" 2>/dev/null
}
# stall_ms FROM TO: TO less FROM, µs to ms; - when either is missing.
stall_ms() {
    [[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ ]] && echo $((($2 - $1) / 1000)) || echo -
}
# cg_mb CGDIR: the cgroup's memory.current in MB, or -.
cg_mb() {
    local b
    b=$(cat -- "$1/memory.current" 2>/dev/null)
    [[ $b =~ ^[0-9]+$ ]] && echo $((b / 1048576)) || echo -
}
# rt_ms: one hyprctl round trip in ms, or "stall" when it fails or takes
# 10 s.
rt_ms() {
    local s e
    s=$(date +%s%N)
    XDG_RUNTIME_DIR=$RT HYPRLAND_INSTANCE_SIGNATURE=$SIG timeout 10 hyprctl -j version >/dev/null 2>&1 || { echo stall; return; }
    e=$(date +%s%N)
    echo $(((e - s) / 1000000))
}

main() {
    local user=${1:?usage: pressure.sh USER [LIMIT_S]} limit=${2:-180}
    local uid
    uid=$(id -u -- "$user") || { echo "PRESSURE error=no-user"; return 1; }
    RT=/run/user/$uid
    SIG=$(find "$RT/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | head -n 1)
    [[ -n $SIG ]] || { echo "PRESSURE error=no-hyprland"; return 1; }
    local hypr shell
    hypr=$(pgrep -u "$uid" -x Hyprland | head -n 1)
    shell=$(pgrep -u "$uid" -x quickshell | head -n 1)
    [[ -n $shell ]] || shell=$(pgrep -u "$uid" -x qs | head -n 1)

    local idle_mem probe desk
    probe=$(cg_of "$BASHPID")
    desk=$(cg_of "$hypr")
    idle_mem="idle_shell_mb=$(rss_mb "$shell") idle_hypr_mb=$(rss_mb "$hypr") idle_used_mb=$(used_mb)"
    idle_mem+=" idle_desk_mb=$(cg_mb "$desk")"
    local idle=() lat=() v i stalls=0
    for ((i = 0; i < 20; i++)); do
        v=$(rt_ms)
        [[ $v == stall ]] && v=10000
        idle+=("$v")
    done

    local probe0 desk0
    probe0=$(stall_us "$probe")
    desk0=$(stall_us "$desk")
    local unit=app-simurvan-pressure-$$
    runuser -u "$user" -- env XDG_RUNTIME_DIR="$RT" systemd-run --user --scope --slice=app.slice \
        --collect --quiet "--unit=$unit" -- \
        bash -c "$PRESSURE_APP" app \
        >/dev/null 2>&1 &
    local app=$! t0 now peak=0 cg p
    t0=$(date +%s%N)
    cg=/sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service/app.slice/$unit.scope
    while kill -0 "$app" 2>/dev/null; do
        now=$(date +%s%N)
        (((now - t0) / 1000000000 >= limit)) && break
        p=$(cat -- "$cg/memory.peak" 2>/dev/null || echo 0)
        ((p > peak)) && peak=$p
        v=$(rt_ms)
        if [[ $v == stall ]]; then
            stalls=$((stalls + 1))
            v=10000
        fi
        lat+=("$v")
        p=$(cat -- "$cg/memory.peak" 2>/dev/null || echo 0)
        ((p > peak)) && peak=$p
    done
    now=$(date +%s%N)
    # The stalls' end, read as the app's run ends: what this script does
    # next (stopping the app, reading the journal) waits in its own cgroup
    # too and is not the app's pressure.
    local probe1 desk1
    probe1=$(stall_us "$probe")
    desk1=$(stall_us "$desk")
    local kill_ms=$(((now - t0) / 1000000)) who
    if kill -0 "$app" 2>/dev/null; then
        who=none
        runuser -u "$user" -- env XDG_RUNTIME_DIR="$RT" systemctl --user kill -s KILL -- "$unit.scope" >/dev/null 2>&1
        wait "$app" 2>/dev/null
    else
        wait "$app" 2>/dev/null
        who=$(killer "$unit")
    fi

    local stalls_mem
    stalls_mem="p_probe_stall_ms=$(stall_ms "$probe0" "$probe1")"
    stalls_mem+=" p_desk_stall_ms=$(stall_ms "$desk0" "$desk1")"

    local alive=alive
    [[ -n $hypr && $(pgrep -u "$uid" -x Hyprland | head -n 1) == "$hypr" ]] || alive=lost
    [[ -n $shell ]] && ! kill -0 "$shell" 2>/dev/null && alive=lost

    echo "PRESSURE p_kill=$kill_ms p_killer=$who p_desktop=$alive" \
        "p_idle_p50=$(pct 50 "${idle[@]}") p_idle_max=$(most "${idle[@]}")" \
        "p_lat_p50=$(pct 50 "${lat[@]}") p_lat_p95=$(pct 95 "${lat[@]}") p_lat_max=$(most "${lat[@]}")" \
        "p_stalls=$stalls p_samples=${#lat[@]} p_peak_mb=$((peak / 1048576))" "$idle_mem" "$stalls_mem"
}

[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
