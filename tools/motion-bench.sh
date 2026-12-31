#!/usr/bin/env bash
# motion-bench.sh: what the moving wallpaper costs on this machine (ADR 0363).
# A tool for measuring, run from a checkout or its raw URL; not installed.
#
#   tools/motion-bench.sh [--dry-run | --watts]
#
# Sets Motion to Moving for 30 s, then to Still for 30 s (the person's
# `wallpaper` settings file, which the shell watches, ADR 0028 and 0355),
# measures each, puts the file back as it was (also on Ctrl+C), and prints
# the two side by side. Nothing needs root:
#   - Intel GPU busy: the share of time the GPU was out of its idle state
#     (i915 rc6_residency_ms, xe idle_residency_ms), and its clock
#     (gt_act_freq_mhz); intel_gpu_top's Render/3D busy and GPU watts too,
#     when it runs as this user (perf_event_paranoid 0, or CAP_PERFMON).
#   - AMD GPU busy: gpu_busy_percent, read each second.
#   - NVIDIA: nvidia-smi's utilisation and watts, only when the card is
#     awake already (asking a sleeping card would wake it and count that).
#   - CPU: the shell's (qs) own share of one core.
#   - Watts: RAPL package and uncore (the Intel iGPU on laptops), which most
#     kernels let only root read: with --watts, sudo asks once and reads
#     only those counters (sudo -n cat); everything else, the settings file
#     above all, stays yours. The script itself refuses to run as root.
#
# It checks it measured what it set: the shell reports each screen's
# wallpaper in $XDG_RUNTIME_DIR/simurvan/motion/<screen>.json (whether its
# Timer ticks, and why not: covered, battery, power saver, reduced motion,
# idle or locked). After each switch and at each half's end the bench reads
# it; a half that is not what it set stops the run, with the reason. A
# shell that reports nothing (one older than ADR 0363), or a still half
# with a shown screen that sent no report, gives UNVERIFIED rows: then
# nothing proves the half is what it set. A half verified at its switch
# whose reports then go is INVALID.
#
# igpu_busy is rc6: the share of time any part of the GPU was awake (the
# display, video, every other program's drawing), not render load. For the
# wallpaper's own drawing install intel-gpu-tools and let intel_gpu_top run
# as you (sysctl kernel.perf_event_paranoid=0 for the run): its Render/3D
# busy and GPU watts are the numbers to compare.
#
# Run it from a terminal that covers less than the screen (half of it, or
# floating): windows over 97 % of a screen freeze the wallpaper, and the
# bench then stops and says so.
#
# Environment: MOTION_BENCH_SECONDS (30), MOTION_BENCH_SETTLE (3 s after
# each switch before measuring), MOTION_BENCH_WAIT (5 s for the shell to
# report the switch), MOTION_BENCH_SYS (/sys), MOTION_STATE (the report
# folder) and MOTION_BENCH_SINCE (reports older than this are not read;
# the running shell's start), the last three for tests.
set -uo pipefail

SYS=${MOTION_BENCH_SYS:-/sys}
EACH=${MOTION_BENCH_SECONDS:-30}
SETTLE=${MOTION_BENCH_SETTLE:-3}
WAIT=${MOTION_BENCH_WAIT:-5}
CONF=${XDG_CONFIG_HOME:-$HOME/.config}/simurvan/wallpaper.json
MOTION_STATE=${MOTION_STATE:-${XDG_RUNTIME_DIR:-/nonexistent}/simurvan/motion}

# ---- Arithmetic (tests/theme_motion_test.sh) ---------------------------
# busy_from_idle ELAPSED_MS IDLE_MS -> busy %, one decimal, 0-100.
busy_from_idle() {
    awk -v e="$1" -v i="$2" 'BEGIN { if (e <= 0) { print "-"; exit } b = 100 * (1 - i / e); if (b < 0) b = 0; if (b > 100) b = 100; printf "%.1f\n", b }'
}
# watts_from_uj DELTA_UJ ELAPSED_MS [RANGE_UJ] -> watts, two decimals; a
# counter that wrapped (negative delta) gets its range added back.
watts_from_uj() {
    awk -v d="$1" -v e="$2" -v m="${3:-0}" 'BEGIN { if (d < 0 && m > 0) d += m; if (e <= 0 || d < 0) { print "-"; exit } printf "%.2f\n", d / (1000 * e) }'
}
# cpu_share TICKS ELAPSED_MS HZ -> % of one core, one decimal.
cpu_share() {
    awk -v t="$1" -v e="$2" -v h="$3" 'BEGIN { if (e <= 0 || h <= 0) { print "-"; exit } printf "%.1f\n", 100 * (t / h) / (e / 1000) }'
}
# mean of the numbers on stdin, one decimal, "-" for none.
mean() {
    awk '$1 ~ /^[0-9.]+$/ { s += $1; n++ } END { if (n) printf "%.1f\n", s / n; else print "-" }'
}

# ---- Sources -------------------------------------------------------------
now_ms() { echo $(($(date +%s%N) / 1000000)); }
first_file() { # first readable file among the globs
    local g f
    for g in "$@"; do
        for f in $g; do
            [[ -r $f ]] && { printf '%s\n' "$f"; return 0; }
        done
    done
    return 1
}
read_num() { # read_num FILE -> its number or nothing
    local v
    [[ -n ${1:-} && -r $1 ]] || return 0
    v=$(<"$1") 2>/dev/null || return 0
    [[ $v =~ ^[0-9]+$ ]] && printf '%s\n' "$v"
}
IDLE_FILE=$(first_file "$SYS/class/drm/card*/gt/gt0/rc6_residency_ms" "$SYS/class/drm/card*/power/rc6_residency_ms" "$SYS/class/drm/card*/device/tile0/gt0/gtidle/idle_residency_ms" || true)
FREQ_FILE=$(first_file "$SYS/class/drm/card*/gt_act_freq_mhz" "$SYS/class/drm/card*/device/tile0/gt0/freq0/act_freq" || true)
AMD_FILE=$(first_file "$SYS/class/drm/card*/device/gpu_busy_percent" || true)
RAPL_PKG=$SYS/class/powercap/intel-rapl:0
RAPL_UNCORE=$(first_file "$SYS/class/powercap/intel-rapl:0:1" || true)
[[ -n $RAPL_UNCORE && $(<"$RAPL_UNCORE/name") != uncore ]] 2>/dev/null && RAPL_UNCORE=""
IGT=$(command -v intel_gpu_top || true)
WATTS=false
# read_energy FILE: a RAPL counter, through sudo only with --watts.
read_energy() {
    local v
    [[ -n ${1:-} && -e $1 ]] || return 0
    if [[ -r $1 ]]; then
        read_num "$1"
    elif $WATTS; then
        v=$(sudo -n cat -- "$1" 2>/dev/null) || return 0
        [[ $v =~ ^[0-9]+$ ]] && printf '%s\n' "$v"
    fi
}
HZ=$(getconf CLK_TCK 2>/dev/null || echo 100)

# The NVIDIA GPU is asked only when it is awake already, and only about
# itself: its display device (PCI class 0x03), never its HDMI sound, whose
# being awake says nothing about the GPU. Prints that device's address.
nvidia_gpu_awake() {
    local d
    for d in "$SYS"/bus/pci/devices/*; do
        [[ $(cat "$d/vendor" 2>/dev/null) == 0x10de && $(cat "$d/class" 2>/dev/null) == 0x03* ]] || continue
        [[ -r $d/power/runtime_status && $(<"$d/power/runtime_status") == active ]] || continue
        printf '%s\n' "${d##*/}"
        return 0
    done
    return 1
}
qs_ticks() { # the shell's utime + stime, in clock ticks
    local p sum=0 f
    for p in $(pgrep -x qs 2>/dev/null; pgrep -x quickshell 2>/dev/null); do
        f=$(cut -d' ' -f14,15 "/proc/$p/stat" 2>/dev/null) || continue
        sum=$((sum + ${f% *} + ${f#* }))
    done
    printf '%s\n' "$sum"
}

# ---- The settings ----------------------------------------------------------
BACKUP=""
HAD=false
# A backup first, or no run: the file is only ever written once it is
# kept. A link is refused (it is not the person's file to write through).
save_settings() {
    if [[ -L $CONF ]]; then
        echo "motion-bench: $CONF is a link; not touched" >&2
        return 1
    fi
    [[ -e $CONF ]] || return 0
    BACKUP=$(mktemp) || { echo "motion-bench: no backup of $CONF could be made; not touched" >&2; return 1; }
    if ! cp -p -- "$CONF" "$BACKUP"; then
        rm -f -- "$BACKUP"
        BACKUP=""
        echo "motion-bench: no backup of $CONF could be made; not touched" >&2
        return 1
    fi
    HAD=true
}
# What the bench last wrote: the file is the person's again the moment it
# holds anything else (CodeRabbit on #421).
LAST=""
untouched() {
    [[ -z $LAST ]] && return 0
    [[ -f $CONF && ! -L $CONF && $(<"$CONF") == "$LAST" ]]
}
# Puts the file back as it was, unless someone changed it during the run:
# then it is left as it is and the backup kept. Non-zero when it could not.
# A write of the bench's own that failed (WRITING) may have emptied the file
# on the way (a full disk): that is the bench's doing, so it is put back too
# (Greptile on #421).
WRITING=false
restore_settings() {
    if [[ -z $LAST ]] && ! $WRITING; then
        [[ -n $BACKUP ]] && rm -f -- "$BACKUP"
        return 0
    fi
    if $WRITING && $HAD && cmp -s -- "$BACKUP" "$CONF"; then
        rm -f -- "$BACKUP"
        WRITING=false
        LAST=""
        return 0
    fi
    if ! $WRITING && ! untouched; then
        echo "motion-bench: $CONF was changed during the run; left as it is${BACKUP:+ (the backup kept at $BACKUP)}" >&2
        LAST=""
        return 1
    fi
    if $HAD; then
        if ! cat -- "$BACKUP" 2>/dev/null >"$CONF"; then
            echo "motion-bench: $CONF could not be put back; the backup kept at $BACKUP" >&2
            return 1
        fi
        rm -f -- "$BACKUP"
    elif [[ -e $CONF ]] && ! rm -f -- "$CONF"; then
        echo "motion-bench: $CONF could not be removed (it was not there before)" >&2
        return 1
    fi
    WRITING=false
    LAST=""
}
# write_settings TEXT: the one write of the settings file.
write_settings() {
    mkdir -p -- "${CONF%/*}" 2>/dev/null && printf '%s\n' "$1" 2>/dev/null >"$CONF"
}
set_motion() { # set_motion moving|still; keeps Reduce on battery off if it was
    local keep="" text
    if $HAD && grep -qE '"reduce_on_battery"[[:space:]]*:[[:space:]]*false' -- "$BACKUP"; then
        keep=',"reduce_on_battery":false'
    fi
    text=$(printf '{"motion":"%s"%s}' "$1" "$keep")
    WRITING=true
    if ! write_settings "$text"; then
        echo "motion-bench: $CONF could not be written; stopped" >&2
        return 1
    fi
    WRITING=false
    LAST=$text
}

# ---- What the shell says it is doing (ADR 0363) -------------------------
# jget FILE KEY -> the key's value in the shell's one-line report.
jget() {
    local v
    v=$(grep -oE "\"$2\":(\"[^\"]*\"|[a-z0-9.]+)" -- "$1" 2>/dev/null | head -n1) || return 0
    v=${v#*:}
    v=${v#\"}
    printf '%s\n' "${v%\"}"
}
# why FILE -> the facts in a report that keep a wallpaper from moving.
why() {
    local f=$1 w=()
    [[ $(jget "$f" kind) == still ]] && w+=("the theme does not move (a picture or colour)")
    [[ $(jget "$f" kind) != still && $(jget "$f" drawn) == false ]] && w+=("its shader or film is not drawn (did not load)")
    [[ $(jget "$f" chosen) == still ]] && w+=("Motion is set to Still")
    [[ $(jget "$f" covered) == true ]] && w+=("covered by windows (fullscreen, or over 97 % of the screen)")
    [[ $(jget "$f" on_battery) == true ]] && w+=("on battery")
    [[ $(jget "$f" power_saver) == true ]] && w+=("power saver")
    [[ $(jget "$f" reduced_motion) == true ]] && w+=("reduced motion")
    [[ $(jget "$f" locked_or_idle) == true ]] && w+=("idle or locked")
    local IFS=,
    printf '%s\n' "${w[*]:-no reason given}"
}
# shell_since -> when the running shell started (epoch s), or nothing.
shell_since() {
    local p st btime ticks newest=""
    btime=$(awk '/^btime/ { print $2 }' /proc/stat 2>/dev/null)
    [[ -n $btime ]] || return 0
    for p in $(pgrep -x qs 2>/dev/null; pgrep -x quickshell 2>/dev/null); do
        st=$(sed 's/^.*) //' "/proc/$p/stat" 2>/dev/null) || continue
        ticks=$(cut -d' ' -f20 <<<"$st")
        [[ $ticks =~ ^[0-9]+$ ]] || continue
        st=$((btime + ticks / HZ))
        [[ -z $newest || $st -gt $newest ]] && newest=$st
    done
    printf '%s\n' "$newest"
}
# monitor_names < hyprctl monitors -j -> each monitor's own "name", one a
# line. Each monitor nests its active and special workspace, each with a
# "name" of its own, so only a "name" key directly in a monitor object
# (depth 1) counts. JSON strings are read whole (escapes included), so a
# brace or the word name inside a description is not mistaken for one;
# a key is a string followed by a colon (Graphite on #421).
monitor_names() {
    grep -oE '"([^"\\]|\\.)*"[[:space:]]*:|"([^"\\]|\\.)*"|[{}]' |
        awk '
            $0 == "{" { depth++; want = 0; next }
            $0 == "}" { depth--; want = 0; next }
            want { want = 0; if (substr($0, length($0)) != ":") { v = substr($0, 2, length($0) - 2); if (v != "") print v }; next }
            depth == 1 && $0 ~ /^"name"[[:space:]]*:$/ { want = 1 }
        '
}
# screens_now -> the screens Hyprland shows now, one name a line, or
# nothing when it cannot be asked (then every report is read).
screens_now() {
    if [[ -n ${MOTION_BENCH_SCREENS+x} ]]; then
        tr ' ' '\n' <<<"$MOTION_BENCH_SCREENS" | grep -v '^$'
        return 0
    fi
    command -v hyprctl >/dev/null || return 0
    hyprctl monitors -j 2>/dev/null | monitor_names
}
# screens_key -> the screens Hyprland shows now as one sorted line, to
# compare a half's start with its end.
screens_key() {
    screens_now | sort -u | tr '\n' ' '
}
# all_reports SINCE -> every report written since the running shell
# started, of any screen, gone or not: what can tell that something
# changed (a screen unplugged during a half changes what the GPU draws).
all_reports() {
    local since=${1:-0} f
    for f in "$MOTION_STATE"/*.json; do
        [[ -f $f ]] || continue
        (($(stat -c %Y -- "$f" 2>/dev/null || echo 0) >= since)) || continue
        printf '%s\n' "$f"
    done
}
# report_files SINCE -> the reports to judge the wallpaper by: of those,
# not marked gone (a screen's wallpaper marks its report when it goes),
# and of a screen Hyprland still shows (Greptile on #421).
report_files() {
    local f name screens
    screens=$(screens_now)
    while IFS= read -r f; do
        [[ $(jget "$f" mode) == gone ]] && continue
        name=$(jget "$f" screen)
        [[ -n $screens ]] && ! grep -qxF -- "$name" <<<"$screens" && continue
        printf '%s\n' "$f"
    done < <(all_reports "${1:-0}")
}
# reports_state [SINCE] -> one "path<TAB>modification time" line per
# report, taken at a half's start for changed_since to compare with.
reports_state() {
    local f
    while IFS= read -r f; do
        printf '%s\t%s\n' "$f" "$(stat -c %y -- "$f" 2>/dev/null)"
    done < <(all_reports "${1:-0}")
}
# changed_since STATE [SINCE] -> the screens whose report is new or was
# written again since STATE (reports_state at the half's start): a pause
# and a restart within a half (a fullscreen window opened and closed)
# rewrite it, and the end check alone would not see it (Greptile on #421).
# Every report counts here, a gone screen's too: only the verdict keeps to
# the screens shown. Each file is compared with itself, never a file's
# time with the clock: a clock stepped back, or a file system's coarse
# times, read a report written before the half as one written during it
# (ADR 0386).
changed_since() {
    local state=$1 f now
    while IFS= read -r f; do
        now=$(stat -c %y -- "$f" 2>/dev/null) || continue
        grep -qxF -- "$f"$'\t'"$now" <<<"$state" || jget "$f" screen
    done < <(all_reports "${2:-0}")
}
# motion_verdict moving|still SINCE -> "ok|wrong|unverified <why>": whether
# the shell's reports (no older than SINCE) say the wallpaper is what the
# half set. Moving: at least one screen ticking; still: none, and a usable
# report from every screen Hyprland shows, since a screen that said
# nothing may still move (CodeRabbit on #421).
motion_verdict() {
    local want=$1 since=${2:-0} f name mode tick ok=() off=() seen="" missing=() s
    while IFS= read -r f; do
        name=$(jget "$f" screen)
        seen+="$name"$'\n'
        mode=$(jget "$f" mode)
        tick=$(jget "$f" ticking)
        if [[ $want == moving ]]; then
            if [[ $mode == moving && $tick == true ]]; then ok+=("$name"); else off+=("$name: $mode ($(why "$f"))"); fi
        else
            if [[ $mode != moving && $tick == false ]]; then ok+=("$name"); else off+=("$name: $mode, its Timer still ticking"); fi
        fi
    done < <(report_files "$since")
    if ((${#ok[@]} + ${#off[@]} == 0)); then
        echo "unverified the shell reported nothing (older than ADR 0363, or not running)"
        return 0
    fi
    while IFS= read -r s; do
        [[ -n $s ]] && ! grep -qxF -- "$s" <<<"$seen" && missing+=("$s")
    done < <(screens_now)
    local IFS=';'
    if [[ $want == moving ]]; then
        if ((${#ok[@]})); then
            echo "ok moving on ${ok[*]}${off:+; not on ${off[*]}}${missing:+; no report from ${missing[*]}}"
        else
            echo "wrong nothing moves: ${off[*]}"
        fi
    else
        if ((${#off[@]})); then
            echo "wrong not still: ${off[*]}"
        elif ((${#missing[@]})); then
            echo "unverified still on ${ok[*]}, but no report from ${missing[*]} (it may still move)"
        else
            echo "ok still on ${ok[*]}"
        fi
    fi
}
# wait_for moving|still SINCE: the verdict once the shell has caught up
# (up to WAIT seconds; a wrong answer may be the old state still).
wait_for() {
    local v t=0
    while :; do
        v=$(motion_verdict "$1" "$2")
        [[ ${v%% *} == wrong && $t -lt $((WAIT * 4)) ]] || break
        sleep 0.25
        t=$((t + 1))
    done
    printf '%s\n' "$v"
}

# ---- One half ----------------------------------------------------------------
# measure NAME -> prints "name busy freq render igt_w amd nv_util nv_w pkg_w unc_w qs_cpu"
measure() {
    local name=$1 work t0 t1 i0 i1 p0 p1 u0 u1 q0 q1 el igt_pid="" nvid
    work=$(mktemp -d)
    : >"$work/freq"
    : >"$work/amd"
    if [[ -n $IGT ]]; then
        timeout $((EACH + 2)) "$IGT" -J -s 1000 -o "$work/igt.json" >/dev/null 2>&1 &
        igt_pid=$!
    fi
    t0=$(now_ms)
    i0=$(read_num "$IDLE_FILE")
    p0=$(read_energy "$RAPL_PKG/energy_uj")
    u0=$(read_energy "${RAPL_UNCORE:+$RAPL_UNCORE/energy_uj}")
    q0=$(qs_ticks)
    local s
    for ((s = 0; s < EACH; s++)); do
        [[ -n $FREQ_FILE ]] && read_num "$FREQ_FILE" >>"$work/freq"
        [[ -n $AMD_FILE ]] && read_num "$AMD_FILE" >>"$work/amd"
        if command -v nvidia-smi >/dev/null && nvid=$(nvidia_gpu_awake); then
            nvidia-smi --id="$nvid" --query-gpu=utilization.gpu,power.draw --format=csv,noheader,nounits 2>/dev/null |
                head -n1 | tr -d ' ' | tr ',' ' ' >>"$work/nv"
        fi
        sleep 1
    done
    t1=$(now_ms)
    i1=$(read_num "$IDLE_FILE")
    p1=$(read_energy "$RAPL_PKG/energy_uj")
    u1=$(read_energy "${RAPL_UNCORE:+$RAPL_UNCORE/energy_uj}")
    q1=$(qs_ticks)
    [[ -n $igt_pid ]] && wait "$igt_pid" 2>/dev/null
    el=$((t1 - t0))
    local busy="-" pkg="-" unc="-" qs="-" render="-" igtw="-" nvu="-" nvw="-"
    [[ -n $i0 && -n $i1 ]] && busy=$(busy_from_idle "$el" $((i1 - i0)))
    [[ -n $p0 && -n $p1 ]] && pkg=$(watts_from_uj $((p1 - p0)) "$el" "$(read_energy "$RAPL_PKG/max_energy_range_uj")")
    [[ -n $u0 && -n $u1 ]] && unc=$(watts_from_uj $((u1 - u0)) "$el" "$(read_energy "$RAPL_UNCORE/max_energy_range_uj")")
    [[ $q1 -gt 0 ]] && qs=$(cpu_share $((q1 - q0)) "$el" "$HZ")
    if [[ -s $work/igt.json ]]; then
        local flat
        flat=$(tr -d '\n\t ' <"$work/igt.json")
        render=$(grep -oE '"Render/3D[^"]*":\{"busy":[0-9.]+' <<<"$flat" | grep -oE '[0-9.]+$' | mean)
        igtw=$(grep -oE '"power":\{"GPU":[0-9.]+' <<<"$flat" | grep -oE '[0-9.]+$' | mean)
    fi
    local freq amd
    freq=$(mean <"$work/freq")
    amd=$(mean <"$work/amd")
    if [[ -s $work/nv ]]; then
        nvu=$(cut -d' ' -f1 "$work/nv" | mean)
        nvw=$(cut -d' ' -f2 "$work/nv" | mean)
    fi
    rm -rf -- "$work"
    printf '%s %s %s %s %s %s %s %s %s %s %s\n' "$name" "$busy" "${freq:--}" "$render" "$igtw" "${amd:--}" "$nvu" "$nvw" "$pkg" "$unc" "$qs"
}

say_sources() {
    echo "  Intel GPU idle counter: ${IDLE_FILE:-none}"
    echo "  Intel GPU clock: ${FREQ_FILE:-none}"
    echo "  intel_gpu_top: ${IGT:-not installed (intel-gpu-tools)}"
    echo "  AMD GPU busy: ${AMD_FILE:-none}"
    if [[ -r $RAPL_PKG/energy_uj ]]; then
        echo "  RAPL watts: readable"
    elif [[ -e $RAPL_PKG/energy_uj ]]; then
        if $WATTS; then echo "  RAPL watts: through sudo (--watts)"; else echo "  RAPL watts: root only (add --watts: sudo reads only those counters)"; fi
    else
        echo "  RAPL watts: none"
    fi
}

main() {
    local dry=false
    if ((EUID == 0)); then
        echo "motion-bench: run it as yourself (it switches your own wallpaper setting); --watts asks sudo only for the power counters" >&2
        return 1
    fi
    case ${1:-} in
        --dry-run) dry=true ;;
        --watts) WATTS=true ;;
        -h | --help) sed -n '2,/^set -uo pipefail/p' "$0" | sed '$d; s/^# \{0,1\}//'; return 0 ;;
        "") ;;
        *) echo "motion-bench: unknown argument: $1 (try --help)" >&2; return 2 ;;
    esac
    echo "motion-bench: moving ${EACH} s, then still ${EACH} s (${SETTLE} s to settle after each switch); $CONF is put back after"
    say_sources
    $dry && return 0
    if $WATTS && [[ -e $RAPL_PKG/energy_uj && ! -r $RAPL_PKG/energy_uj ]]; then
        sudo -v || { echo "motion-bench: sudo said no; run without --watts" >&2; return 1; }
    fi
    save_settings || return 1
    trap 'restore_settings' EXIT
    trap 'exit 130' INT TERM
    local since moving still v unverified=false invalid=()
    since=${MOTION_BENCH_SINCE-$(shell_since)}
    if [[ -z $since ]]; then
        since=0
        [[ -z ${MOTION_BENCH_SINCE+x} ]] && echo "motion-bench: no shell (qs) seems to be running"
    fi
    # One half: set, wait for the shell to say so, settle, measure, check
    # it stayed so. A half that is not what it set stops the run.
    half() { # half moving|still -> its row in $row
        set_motion "$1" || return 1
        v=$(wait_for "$1" "$since")
        local first=${v%% *}
        case $first in
            wrong)
                echo "motion-bench: the $1 half is not $1: ${v#* }; stopped (nothing measured would be the $1 wallpaper's)" >&2
                return 3 ;;
            unverified) unverified=true; echo "  $1: UNVERIFIED, ${v#* }" ;;
            *) echo "  $1: ${v#* }" ;;
        esac
        sleep "$SETTLE"
        local st0 changed s0 s1 settled bad="" w
        # Read again once settled, and at the end: a half verified at its
        # switch whose reports then go (marked gone while it settles, or
        # removed while it measures; changed_since sees neither) is not
        # verified any more (CodeRabbit on #421).
        settled=$(motion_verdict "$1" "$since")
        s0=$(screens_key)
        st0=$(reports_state "$since")
        row=$(measure "$1")
        v=$(motion_verdict "$1" "$since")
        changed=$(changed_since "$st0" "$since" | tr '\n' ' ')
        s1=$(screens_key)
        for w in "$settled" "$v"; do
            if [[ ${w%% *} == wrong ]]; then
                bad="the $1 half did not stay $1 (${w#* }): its row is not the $1 wallpaper's"
            elif [[ ${w%% *} == unverified && $first == ok ]]; then
                bad="the $1 half lost its reports (${w#* }): nothing shows its row is the $1 wallpaper's"
            fi
            [[ -n $bad ]] && break
        done
        if [[ -n $bad ]]; then
            invalid+=("$bad")
        elif [[ -n $changed ]]; then
            invalid+=("the $1 half: its state changed during the half on ${changed% } (a pause, a window, the battery, a screen unplugged): its row mixes states")
        elif [[ $s0 != "$s1" ]]; then
            invalid+=("the $1 half: the screens changed during the half (${s0% } -> ${s1% }): its row mixes screens")
        fi
        if ! untouched; then
            return 1
        fi
    }
    local row="" r
    half moving
    r=$?
    if ((r != 0)); then
        restore_settings
        trap - EXIT
        return "$r"
    fi
    moving=$row
    half still
    r=$?
    if ((r != 0)); then
        restore_settings
        trap - EXIT
        return "$r"
    fi
    still=$row
    if ! restore_settings; then
        trap - EXIT
        return 1
    fi
    trap - EXIT
    printf '\n'
    {
        echo "half igpu_busy_% igpu_mhz render3d_% igpu_W amd_busy_% nv_util_% nv_W pkg_W uncore_W qs_cpu_%"
        echo "$moving"
        echo "$still"
    } | if command -v column >/dev/null; then column -t; else cat; fi
    echo
    echo "igpu_busy_% is rc6: time any part of the Intel GPU was awake (the display, video, other programs), not render load."
    if [[ -z $IGT ]]; then
        echo "For the wallpaper's own drawing install intel-gpu-tools (intel_gpu_top) and run with kernel.perf_event_paranoid=0: render3d_% and igpu_W are then filled."
    else
        echo "render3d_% and igpu_W: intel_gpu_top (intel-gpu-tools); '-' when it could not run as you (kernel.perf_event_paranoid=0 for the run)."
    fi
    echo "'-': not readable here."
    if $unverified; then
        echo "UNVERIFIED: the shell did not report what the wallpaper did, so nothing shows the moving half moved or the still half stopped."
    fi
    local i
    for i in "${invalid[@]}"; do
        echo "INVALID: $i"
    done
    ((${#invalid[@]} == 0)) || return 3
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
