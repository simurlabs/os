#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the checks, as the files hold them
# The login bench's own arithmetic (tests/e2e/bench_stats.py,
# tests/e2e/bench_screens.py) on fixtures whose answers are known, and its
# scripts' shape: the numbers Saman reads off the bench must be right
# before any of them is believed.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E=$ROOT/tests/e2e
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT

# Two sides, five normal boots each and a first boot: a, the baseline,
# 1000..1040 ms; b 1500..1540 (beyond noise); c the same as a (within).
{
    printf 'side\tboot\tfirst\tmetric\tvalue\n'
    for s in a b c; do
        printf '%s\t1\t1\te_desktop\t9999\n' "$s"
        for i in 0 1 2 3 4; do
            case $s in a | c) v=$((1000 + i * 10)) ;; b) v=$((1500 + i * 10)) ;; esac
            printf '%s\t%s\t0\te_desktop\t%s\n' "$s" $((i + 2)) "$v"
        done
        printf '%s\t7\t0\te_first\t-\n' "$s"
    done
} >"$w/bench.tsv"
printf 'cpu\tAMD EPYC 7763\t4\tAMD EPYC 7763 64-Core Processor\n' >"$w/cpu.tsv"
python3 "$E/bench_stats.py" "$w/bench.tsv" "$w/cpu.tsv" >"$w/out.md"
check "stats: it reads" test $? -eq 0
row() { grep -F "| e_desktop (Return -> the desktop complete (enter-to-desktop)) | $1 |" "$w/out.md"; }
check "stats: n, median, min, max, stddev of the normal boots only" bash -c '[[ "$1" == *"| a | 5 | 1020 | 1000 | 1040 | 16 | baseline |"* ]]' _ "$(row a)"
check "stats: a real difference is beyond noise" bash -c '[[ "$1" == *"| b | 5 | 1520 | 1500 | 1540 | 16 | +500 ["*"] beyond noise |"* ]]' _ "$(row b)"
check "stats: no difference is within noise" bash -c '[[ "$1" == *"| c | 5 | 1020 | 1000 | 1040 | 16 | +0 ["*"] within noise |"* ]]' _ "$(row c)"
check "stats: the runner's CPU is named" grep -qF 'Runner CPU: AMD EPYC 7763 4 AMD EPYC 7763 64-Core Processor.' "$w/out.md"
check "stats: the first boots apart" grep -qxF '| e_desktop | 9999 | 9999 | 9999 |' "$w/out.md"
check "stats: an unmeasured value is no row" bash -c '! grep -q "^| e_first (" "$1"' _ "$w/out.md"
python3 "$E/bench_stats.py" "$w/bench.tsv" "$w/cpu.tsv" | cmp -s - "$w/out.md"
check "stats: the same TSV, the same report (seeded)" test $? -eq 0
printf 'side\tboot\tfirst\tmetric\tvalue\n' >"$w/empty.tsv"
python3 "$E/bench_stats.py" "$w/empty.tsv" >/dev/null 2>&1
check "stats: no row is an error" test $? -eq 2

# One boot's watch: black, the splash, the login screen at 10.2 s, the
# password typed at 30.0 s, the cover (dark), the desktop light at 33.4 s.
cat >"$w/watch.tsv" <<'T'
seconds	kind	black	mean	png
0.001	black	0.9990	0,0,0	a.png
5.500	splash	0.0000	26,29,35	b.png
10.200	greeter	0.0001	30,32,37	c.png
10.300	greeter	0.0001	30,32,37	-
# E2E-GREETER-READY at 12.000
# typed at 30.000
30.100	greeter	0.0001	30,32,37	-
31.000	night	0.0000	26,29,36	d.png
33.000	other	0.0000	120,119,118	e.png
33.400	light	0.0000	245,242,236	f.png
# E2E-DESKTOP-SHOWN at 33.500
T
check "screens: power-on to the login screen, Return to the desktop seen" test "$(python3 "$E/bench_screens.py" "$w/watch.tsv")" = "screen_greeter=10200 screen_desktop=3400"
grep -v '^# typed' "$w/watch.tsv" >"$w/untyped.tsv"
check "screens: never typed, no desktop time" test "$(python3 "$E/bench_screens.py" "$w/untyped.tsv")" = "screen_greeter=10200 screen_desktop=-"

# The guest reads the journal as JSON, whose fields come in any order: a
# MESSAGE that is not the last field must not take the fields after it
# (bench run 48400658839: every head boot's first=, the speed line's last
# field, read as "-" but one, and limit= read as no","__MONOTONIC...).
eval "$(sed -n '/^jline() {/,/^}/p' "$E/bench-guest.sh")"
# shellcheck disable=SC2317,SC2329  # called by the eval'd jline
journalctl() {
    printf '%s\n' '{"MESSAGE":"other line","__MONOTONIC_TIMESTAMP":"1","__REALTIME_TIMESTAMP":"2"}' \
        '{"MESSAGE":"SIMURVAN-HANDOFF enter-to-desktop=2341 limit=no first=1578","__MONOTONIC_TIMESTAMP":"12157261","_BOOT_ID":"0c6d","__REALTIME_TIMESTAMP":"1796852187774599"}' \
        '{"__REALTIME_TIMESTAMP":"9","MESSAGE":"say \"hi\" first","__MONOTONIC_TIMESTAMP":"8"}'
}
check "guest: a MESSAGE before other fields is read whole and alone" \
    test "$(jline simurvan-handoff '^SIMURVAN-HANDOFF ')" = "$(printf '12157261\t1796852187774599\tSIMURVAN-HANDOFF enter-to-desktop=2341 limit=no first=1578')"
check "guest: a quote inside a MESSAGE is kept" \
    test "$(jline x '^say ')" = "$(printf '8\t9\tsay \\"hi\\" first')"
unset -f journalctl jline

# The guest follows the journal; it never asks the session while it is timed.
check "guest: no hyprctl, no runuser, no polling sleep" bash -c '! grep -qE "^[^#]*(hyprctl|runuser|sleep )" "$1"' _ "$E/bench-guest.sh"
check "guest: its unit holds up no target" grep -qx 'Type=exec' "$E/bench-e2e.service"
check "runner: boots interleaved, the start rotating each round" grep -qF 's=${sides[$(((i + r - 1) % k))]}' "$E/bench-x86_64.sh"
# ADR 0394: memory pressure after the timed login, the same script on any
# machine. Its arithmetic and its reading of who stopped the app:
# shellcheck source=tests/e2e/pressure.sh
source "$E/pressure.sh"
# ADR 0402: the app keeps what it reads (32 MiB of random bytes in, at
# least that much held); it reads the source it is given.
head -c 33554432 /dev/urandom >"$w/random.bin"
kept=$(bash -c "$PRESSURE_APP" app "$w/random.bin" | sed -n 's/^kept_kb=//p')
check "pressure: the app keeps every byte it reads" test "${kept:-0}" -ge 32768
check "pressure: the app reads random bytes when given no source" grep -qF '"${1:-/dev/urandom}"' <<<"$PRESSURE_APP"
check "pressure: the app is what pressure.sh starts" grep -qF 'bash -c "$PRESSURE_APP" app' "$E/pressure.sh"
check "pressure: median of an odd count" test "$(pct 50 30 10 20)" = 20
check "pressure: 95th percentile by nearest rank" test "$(pct 95 $(seq 1 100))" = 95
check "pressure: one value is every percentile" test "$(pct 95 7)" = 7
check "pressure: no value is -" test "$(pct 50)" = -
check "pressure: the worst" test "$(most 3 41 12)" = 41
check "pressure: no worst is -" test "$(most)" = -
journalctl() {
    case "$*" in
        *systemd-oomd*) printf '%s\n' "${OOMD_LOG:-}" ;;
        *" -k "*) printf '%s\n' "${KERNEL_LOG:-}" ;;
    esac
}
OOMD_LOG='Killed /user.slice/user-1000.slice/user@1000.service/app.slice/app-simurvan-pressure-77.scope due to memory pressure for /user.slice/user-1000.slice/user@1000.service/app.slice being 63.10% > 50.00% for > 20s with reclaim activity'
check "pressure: systemd-oomd's line names the scope it stopped" test "$(killer app-simurvan-pressure-77)" = oomd
OOMD_LOG='' KERNEL_LOG='oom-kill:constraint=CONSTRAINT_NONE,nodemask=(null),cpuset=/,mems_allowed=0,global_oom,task_memcg=/user.slice/user-1000.slice/user@1000.service/app.slice/app-simurvan-pressure-77.scope,task=bash,pid=4242,uid=1000'
check "pressure: the kernel's oom-kill line names the app's cgroup" test "$(killer app-simurvan-pressure-77)" = kernel
KERNEL_LOG='oom-kill:constraint=CONSTRAINT_NONE,task_memcg=/user.slice/user-1000.slice/session-2.scope,task=Hyprland,pid=900,uid=1000'
check "pressure: another cgroup's kill is not the app's" test "$(killer app-simurvan-pressure-77)" = none
check "pressure: another scope's oomd kill is not the app's" bash -c 'OOMD_LOG="Killed /x/app-simurvan-pressure-770.scope due to" ; [[ $OOMD_LOG != *"app-simurvan-pressure-77.scope"* ]]'
# A desktop that does not answer is a stall, counted, never dropped.
mkdir -p "$w/stub"
printf '#!/bin/sh\nexit 1\n' >"$w/stub/hyprctl"
chmod +x "$w/stub/hyprctl"
check "pressure: a failed round trip is a stall" test "$(PATH="$w/stub:$PATH" RT=$w SIG=x rt_ms)" = stall
check "pressure: a stall counts as 10000 ms and is kept" bash -c 'grep -qF "stalls=\$((stalls + 1))" "$1" && grep -qF "v=10000" "$1" && ! grep -qE "\[\[ \\\$v != - \]\] && (lat|idle)\+=" "$1"' _ "$E/pressure.sh"
check "pressure: its line says the stalls" grep -qF 'p_stalls=$stalls' "$E/pressure.sh"
# Memory at idle (ADR 0396), from stand-in /proc files.
mkdir -p "$w/proc/42"
printf 'Name:\tqs\nVmRSS:\t  187392 kB\n' >"$w/proc/42/status"
printf 'MemTotal:        4012000 kB\nMemFree:  100 kB\nMemAvailable:    3091360 kB\n' >"$w/meminfo"
check "idle: a process's resident memory in MB" test "$(PROC=$w/proc rss_mb 42)" = 183
check "idle: no process is -" test "$(PROC=$w/proc rss_mb '')" = -
check "idle: a gone process is -" test "$(PROC=$w/proc rss_mb 43)" = -
check "idle: used memory is total less available" test "$(MEMINFO=$w/meminfo used_mb)" = 899
check "idle: the line carries memory at idle" grep -qF 'idle_shell_mb=$(rss_mb "$shell") idle_hypr_mb=$(rss_mb "$hypr") idle_used_mb=$(used_mb)' "$E/pressure.sh"
# Who waited on memory (ADR 0406), from stand-in cgroup files.
mkdir -p "$w/proc/44" "$w/cg/user.slice/user-1000.slice/session-2.scope"
printf '0::/user.slice/user-1000.slice/session-2.scope\n' >"$w/proc/44/cgroup"
check "stall: a process's cgroup directory" test "$(PROC=$w/proc CGROOT=$w/cg cg_of 44)" = "$w/cg/user.slice/user-1000.slice/session-2.scope"
check "stall: a gone process has none" test -z "$(PROC=$w/proc CGROOT=$w/cg cg_of 45)"
D=$w/cg/user.slice/user-1000.slice/session-2.scope
printf 'some avg10=1.00 avg60=0.50 avg300=0.10 total=7340123\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=1200\n' >"$D/memory.pressure"
check "stall: the cgroup's memory stall is some's total (µs), never full's" test "$(stall_us "$D")" = 7340123
check "stall: no pressure file, no stall" test -z "$(stall_us "$w/cg/none")"
check "stall: the growth in ms" test "$(stall_ms 1000000 7340123)" = 6340
check "stall: a missing reading is -" test "$(stall_ms '' 7340123)" = -
printf '1073741824\n' >"$D/memory.current"
check "stall: a cgroup's memory in MB" test "$(cg_mb "$D")" = 1024
check "stall: no cgroup's memory is -" test "$(cg_mb "$w/cg/none")" = -
check "stall: the line carries the desktop's memory and who waited" bash -c 'grep -qF "idle_desk_mb=\$(cg_mb \"\$desk\")" "$1" && grep -qF "p_probe_stall_ms=\$(stall_ms \"\$probe0\" \"\$probe1\")" "$1" && grep -qF "p_desk_stall_ms=\$(stall_ms \"\$desk0\" \"\$desk1\")" "$1"' _ "$E/pressure.sh"
check "stall: the end read as the app's run ends, before the journal is read for its killer" bash -c 'awk "/probe1=\\\$\\(stall_us/{e=NR} /who=\\\$\\(killer/{k=NR} END{exit !(e && k && e < k)}" "$1"' _ "$E/pressure.sh"
check "stall: the summary names them" bash -c 'for k in idle_desk_mb p_probe_stall_ms p_desk_stall_ms; do grep -qF "(\"$k\"," "$1" || exit 1; done' _ "$E/bench_stats.py"
unset -f journalctl pct most killer rt_ms main rss_mb used_mb cg_of stall_us stall_ms cg_mb
check "pressure: it never sleeps" bash -c '! grep -qE "^[^#]*\bsleep\b" "$1"' _ "$E/pressure.sh"
check "pressure: the app goes where apps go (app.slice scope)" grep -qF 'systemd-run --user --scope --slice=app.slice' "$E/pressure.sh"
check "guest: pressure only after the timed login's line" bash -c 'awk "/say \"E2E-BENCH /{b=NR} /pressure.sh saman/{p=NR} END{exit !(b && p > b)}" "$1"' _ "$E/bench-guest.sh"
check "live: the pressure script is fetched and installed" bash -c 'grep -qF "bench-guest.sh pressure.sh bench-e2e.service" "$1" && grep -qF "install -m755 /root/pressure.sh /mnt/root/e2e/pressure.sh" "$1"' _ "$E/bench-live.sh"
check "runner: serves it and reads its line into the table" bash -c 'grep -qF "\$HERE/pressure.sh" "$1" && grep -qF "E2E: E2E-PRESSURE " "$1"' _ "$E/bench-x86_64.sh"
{
    printf 'side\tboot\tfirst\tmetric\tvalue\n'
    for i in 2 3; do printf 'a\t%s\t0\tp_kill\t2%s000\n' "$i" "$i"; done
} >"$w/press.tsv"
{
    # Who stopped the app: one side nobody and the kernel twice each, the
    # other systemd-oomd four times. A median of codes would say oomd for
    # the first; the outcome table counts.
    for i in 2 3; do printf 'a\t%s\t0\tp_killer\t0\n' "$i"; done
    for i in 4 5; do printf 'a\t%s\t0\tp_killer\t2\n' "$i"; done
    for i in 2 3 4 5; do printf 'b\t%s\t0\tp_killer\t1\n' "$i"; done
    for i in 2 3 4 5; do printf 'b\t%s\t0\tp_desktop\t1\n' "$i"; done
} >>"$w/press.tsv"
printf 'a\t2\t0\tidle_shell_mb\t183\na\t3\t0\tidle_shell_mb\t185\n' >>"$w/press.tsv"
python3 "$E/bench_stats.py" "$w/press.tsv" >"$w/press.md"
check "stats: memory at idle is named" grep -qF "| idle_shell_mb (memory at idle: the shell's resident memory (MB, ADR 0396)) | a | 2 | 184 |" "$w/press.md"
check "stats: who stopped the app is counted, never a median" bash -c 'grep -qxF "| nobody | 2 of 4 | 0 of 4 |" "$1" && grep -qxF "| the kernel | 2 of 4 | 0 of 4 |" "$1" && grep -qxF "| systemd-oomd | 0 of 4 | 4 of 4 |" "$1" && ! grep -q "^| p_killer" "$1"' _ "$w/press.md"
printf 'side\tboot\tfirst\tmetric\tvalue\na\t1\t1\tp_killer\t2\na\t1\t1\tp_desktop\t1\nb\t1\t1\tp_killer\t1\nb\t1\t1\tp_desktop\t0\n' >"$w/first.tsv"
python3 "$E/bench_stats.py" "$w/first.tsv" >"$w/first.md"
check "stats: a first boot's outcomes are named" bash -c 'grep -qxF "| p_killer (pressure: who stopped the app) | the kernel | systemd-oomd |" "$1" && grep -qxF "| p_desktop (pressure: the desktop after) | the same Hyprland and shell | lost |" "$1"' _ "$w/first.md"
check "stats: the desktop after is counted" grep -qxF '| the same Hyprland and shell | 0 of 0 | 4 of 4 |' "$w/press.md"
check "stats: the pressure rows are named" grep -qF '| p_kill (pressure: the app started -> the app gone (ADR 0394)) | a | 2 | 22500 |' "$w/press.md"

for f in bench-guest.sh bench-live.sh bench-x86_64.sh pressure.sh; do
    check "bash -n $f" bash -n "$E/$f"
done

printf 'bench: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
