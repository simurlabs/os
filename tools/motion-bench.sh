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
# Run it from a terminal that covers less than the screen (half of it, or
# floating): windows over 85 % of a screen freeze the wallpaper (ADR 0363),
# and then both halves measure the same still desktop.
#
# Environment: MOTION_BENCH_SECONDS (30), MOTION_BENCH_SETTLE (3 s after
# each switch before measuring), MOTION_BENCH_SYS (/sys, for tests).
set -uo pipefail

SYS=${MOTION_BENCH_SYS:-/sys}
EACH=${MOTION_BENCH_SECONDS:-30}
SETTLE=${MOTION_BENCH_SETTLE:-3}
CONF=${XDG_CONFIG_HOME:-$HOME/.config}/simurvan/wallpaper.json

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
restore_settings() {
    if [[ -z $LAST ]]; then
        [[ -n $BACKUP ]] && rm -f -- "$BACKUP"
        return 0
    fi
    if ! untouched; then
        echo "motion-bench: $CONF was changed during the run; left as it is${BACKUP:+ (the backup kept at $BACKUP)}" >&2
        LAST=""
        return 1
    fi
    if $HAD; then
        if ! cat -- "$BACKUP" >"$CONF" 2>/dev/null; then
            echo "motion-bench: $CONF could not be put back; the backup kept at $BACKUP" >&2
            return 1
        fi
        rm -f -- "$BACKUP"
    elif ! rm -f -- "$CONF"; then
        echo "motion-bench: $CONF could not be removed (it was not there before)" >&2
        return 1
    fi
    LAST=""
}
set_motion() { # set_motion moving|still; keeps Reduce on battery off if it was
    local keep="" text
    if $HAD && grep -qE '"reduce_on_battery"[[:space:]]*:[[:space:]]*false' -- "$BACKUP"; then
        keep=',"reduce_on_battery":false'
    fi
    text=$(printf '{"motion":"%s"%s}' "$1" "$keep")
    if ! mkdir -p -- "${CONF%/*}" 2>/dev/null || ! printf '%s\n' "$text" 2>/dev/null >"$CONF"; then
        echo "motion-bench: $CONF could not be written; stopped" >&2
        return 1
    fi
    LAST=$text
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
        -h | --help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; return 0 ;;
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
    local moving still
    set_motion moving || return 1
    sleep "$SETTLE"
    moving=$(measure moving)
    if ! untouched; then
        restore_settings
        trap - EXIT
        return 1
    fi
    set_motion still || return 1
    sleep "$SETTLE"
    still=$(measure still)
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
    echo "igpu_busy_%: time the Intel GPU was out of idle (rc6); render3d_% and igpu_W: intel_gpu_top; '-': not readable here."
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
