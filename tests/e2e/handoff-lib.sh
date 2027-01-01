# shellcheck shell=bash
# ADR 0041 and ADR 0048: the boot screen's frame handed on to the desktop,
# proven by the ISO E2E. Test-only: nothing here is on the image.
#
# The screen is the proof (check_handoff.py --held: QEMU's screen every
# 0.1 s from the boot screen to the login screen, and from the password to
# the desktop, never a console frame). This file holds the two halves
# around it:
#
# Guest (iso-guest.sh, dual-guest.sh; served to the guest by the runners):
#   e2e_handoff_hops ROOT    what the installed system at ROOT carries of
#                            each hop of ADR 0041, as one line
#                            "retain=yes closefb=no ...", read from its unit
#                            files, greetd's configuration, the binaries'
#                            own strings and /proc/cmdline. The guests say
#                            it as "E2E-HANDOFF-HOPS <line>" on the serial
#                            console.
#   e2e_desktop_layers USER  0 once USER's newest Hyprland lists both of
#                            the shell's layers (simurvan-island,
#                            simurvan-rail), not the cover (simurvan-cover,
#                            ADR 0074), and the cover has said it is gone
#                            ($XDG_RUNTIME_DIR/simurvan-handoff-done): the
#                            desktop is on the screen, complete
#                            (e2e_desktop_complete LAYERS RUNDIR, the same
#                            on what hyprctl printed).
#
#   e2e_handoff_speed        ADR 0074: the desktop's cover's speed line
#                            (journalctl -t simurvan-handoff), waited for
#                            up to 10 s: "SIMURVAN-HANDOFF enter-to-desktop=MS
#                            steps=..." or nothing. The guests say its time
#                            as "E2E-TIME enter-to-desktop MS".
#
# Runner (iso-x86_64.sh, dualboot-x86_64.sh), after the VM stopped:
#   e2e_handoff_verdict TSV LOG [nosplash]
#                            the verdict on boot 1's handoff, one line that
#                            starts PASS, MEASURE or FAIL. FAIL (exit 1)
#                            only when the guest said every hop is built
#                            and the screen still showed a console frame:
#                            until then a frame not held is a measurement
#                            (exit 0), never a red check (ADR 0048).
#                            With "nosplash" (ADR 0180: a boot with no boot
#                            screen, judged to the login screen by
#                            check_handoff.py --nosplash) only the span from
#                            the password to the desktop is judged
#                            (--held-from-login).
#
#   e2e_login_verdict TSV LOG [TIMINGS]
#                            ADR 0074: the verdict on boot 1's login, one
#                            line that starts PASS or FAIL (exit 1): the
#                            screens from the password to the desktop are
#                            one picture (check_handoff.py --login: none
#                            darker than the login screen's background, a
#                            monotonic cross-fade), and the guest's own
#                            time from Return to the desktop's first
#                            complete frame (E2E-TIME enter-to-desktop) is
#                            at most the gate of the runner's CPU class
#                            (e2e_enter_gate, from TIMINGS's cpu row;
#                            E2E_ENTER_GATE_MS, 4500, for any other). Always a
#                            check, never a measurement.
#
# The hops (ADR 0041's decisions 1 to 4), each a fact the installed system
# either carries or not:
#   retain       plymouth-quit.service quits with `--retain-splash`
#                (its effective ExecStart, drop-ins included)
#   closefb      Simurvan's Plymouth closes its last framebuffer instead of
#                removing it: its DRM renderer carries CLOSEFB
#                (DRM_IOCTL_MODE_CLOSEFB, Linux 6.8)
#   vt_graphics  greetd leaves the VT in graphics mode: the configuration
#                greetd.service runs with says `keep_graphics_mode = true`
#                in [terminal], and the greetd binary knows that key
#   same_vt      greetd's VT is the one Plymouth held (tty1, or the
#                plymouth.tty= on the command line), and is the active VT
#                once the login screen is up
#   adopt        Hyprland adopts a lit display: Simurvan's Hyprland (its
#                adopt-frame.patch, ADR 0076) or aquamarine knows
#                SIMURVAN_ADOPT_FRAME and both the greeter and the session
#                set it (ADR 0076 the greeter, ADR 0181 the session); and
#                Simurvan's Hyprland finishes its start-up zoom when the
#                hold ends (ADR 0181: upstream draws a new display's first
#                frames at 2x, which showed the cover twice its size over
#                the frame held)
#   leave        the greeter's Hyprland leaves its last frame as it exits
#                (ADR 0074): Simurvan's Hyprland knows SIMURVAN_LEAVE_FRAME
#                (it closes its scanout framebuffers and keeps its backend;
#                packaging/hyprland, leave-frame.patch), and both the
#                greeter and the session set it (through bin/leave-frame)
#   splash_hold  the boot screen's frame was held for the login screen this
#                boot (ADR 0076): simurvan-splash-hold said it held a
#                display device (its journal, HANDOFF_JOURNAL in tests).
#                A fact of the running boot, not of the files: on the CI
#                VM Plymouth draws on /dev/fb0, the hold finds none of its
#                cards and the night shows before the login screen, so the
#                boot screen's span stays a measurement until it holds
#                (ADR 0181; the password's span is e2e_login_verdict's,
#                always a check)
#
# Stand-ins for tests (tests/handoff_test.sh): ROOT is a fake root; its
# proc/cmdline and sys/class/tty/tty0/active are read when they exist.
# HANDOFF_CHECK names check_handoff.py (default: beside this file).

E2E_HANDOFF_HOPS=(retain closefb vt_graphics same_vt adopt leave splash_hold)

_handoff_unit_files() { # _handoff_unit_files ROOT UNIT: the unit's file and drop-ins, in systemd's order
    local root=$1 unit=$2 d f name
    local -A drop=()
    for d in usr/lib run etc; do
        [[ -f $root/$d/systemd/system/$unit ]] && f=$root/$d/systemd/system/$unit
    done
    [[ -n ${f:-} ]] && printf '%s\n' "$f"
    # A drop-in of one name in /etc wins over /run, which wins over /usr/lib;
    # they apply in the order of their names.
    for d in usr/lib run etc; do
        for f in "$root/$d/systemd/system/$unit.d"/*.conf; do
            [[ -f $f ]] || continue
            name=${f##*/}
            drop[$name]=$f
        done
    done
    for name in $(printf '%s\n' "${!drop[@]}" | LC_ALL=C sort); do
        printf '%s\n' "${drop[$name]}"
    done
}

_handoff_execstart() { # _handoff_execstart ROOT UNIT: its effective ExecStart= lines, one per line
    local root=$1 unit=$2 f line
    local -a cmds=()
    while IFS= read -r f; do
        while IFS= read -r line; do
            line=${line#"${line%%[![:space:]]*}"}
            [[ $line == ExecStart=* ]] || continue
            line=${line#ExecStart=}
            if [[ -z $line ]]; then
                cmds=()
            else
                cmds+=("$line")
            fi
        done <"$f"
    done < <(_handoff_unit_files "$root" "$unit")
    ((${#cmds[@]})) && printf '%s\n' "${cmds[@]}"
    return 0
}

_handoff_greetd_config() { # _handoff_greetd_config ROOT: the configuration greetd.service runs with
    local root=$1 cmd conf=/etc/greetd/config.toml
    cmd=$(_handoff_execstart "$root" greetd.service | tail -n 1)
    if [[ $cmd =~ (--config|-c)[[:space:]=]+([^[:space:]]+) ]]; then
        conf=${BASH_REMATCH[2]}
    fi
    printf '%s\n' "$root/${conf#/}"
}

_handoff_terminal() { # _handoff_terminal FILE KEY: KEY's value in [terminal] of a greetd TOML, quotes and comments off
    awk -v key="$2" '
        /^[[:space:]]*\[/ { inside = ($0 ~ /^[[:space:]]*\[terminal\][[:space:]]*(#.*)?$/); next }
        inside {
            line = $0
            sub(/#.*/, "", line)
            if (match(line, "^[[:space:]]*" key "[[:space:]]*=")) {
                v = substr(line, RLENGTH + 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                gsub(/"/, "", v)
                print v
                exit
            }
        }' "$1" 2>/dev/null
}

_handoff_has() { # _handoff_has STRING FILE...: some FILE holds STRING (binary files too)
    local s=$1 f
    shift
    for f in "$@"; do
        [[ -f $f ]] && grep -aqF -- "$s" "$f" && return 0
    done
    return 1
}

_handoff_yes() { if "$@"; then echo yes; else echo no; fi; }

_handoff_retain() {
    _handoff_execstart "$1" plymouth-quit.service | grep -E '(^|[[:space:]/-])plymouth[[:space:]]' | grep -qE '[[:space:]]quit([[:space:]]|$)' &&
        _handoff_execstart "$1" plymouth-quit.service | grep -qE '[[:space:]]--retain-splash([[:space:]]|$)'
}

_handoff_vt_graphics() {
    local conf
    conf=$(_handoff_greetd_config "$1")
    [[ $(_handoff_terminal "$conf" keep_graphics_mode) == true ]] && _handoff_has keep_graphics_mode "$1/usr/bin/greetd"
}

_handoff_same_vt() {
    local root=$1 conf vt tty=tty1 cmdline active
    conf=$(_handoff_greetd_config "$root")
    vt=$(_handoff_terminal "$conf" vt)
    [[ $vt =~ ^[0-9]+$ ]] || return 1
    cmdline=$(cat "$root/proc/cmdline" 2>/dev/null)
    if [[ " $cmdline " =~ [[:space:]]plymouth\.tty=(/dev/)?(tty[0-9]+)[[:space:]] ]]; then
        tty=${BASH_REMATCH[2]}
    fi
    [[ $tty == "tty$vt" ]] || return 1
    if [[ -f $root/sys/class/tty/tty0/active ]]; then
        active=$(cat "$root/sys/class/tty/tty0/active" 2>/dev/null)
        [[ $active == "tty$vt" ]] || return 1
    fi
    return 0
}

_handoff_adopt() {
    local root=$1
    { _handoff_has SIMURVAN_ADOPT_FRAME "$root/usr/bin/Hyprland" ||
        _handoff_has SIMURVAN_ADOPT_FRAME "$root"/usr/lib/libaquamarine.so*; } &&
        _handoff_has 'no start-up zoom' "$root/usr/bin/Hyprland" &&
        _handoff_has SIMURVAN_ADOPT_FRAME "$root/usr/share/simurvan/bin/greeter" &&
        _handoff_has SIMURVAN_ADOPT_FRAME "$root/usr/share/simurvan/bin/session"
}

_handoff_leave() {
    local root=$1
    _handoff_has SIMURVAN_LEAVE_FRAME "$root/usr/bin/Hyprland" &&
        _handoff_has SIMURVAN_LEAVE_FRAME "$root/usr/share/simurvan/bin/greeter" &&
        _handoff_has SIMURVAN_LEAVE_FRAME "$root/usr/share/simurvan/bin/session"
}

_handoff_splash_hold() {
    ${HANDOFF_JOURNAL:-journalctl -b -q --no-pager -o cat} -t splash-hold 2>/dev/null |
        grep -qE '^simurvan: holding [1-9][0-9]* display device\(s\) for the login screen'
}

e2e_handoff_hops() { # e2e_handoff_hops ROOT: "retain=yes|no closefb=... vt_graphics=... same_vt=... adopt=... leave=... splash_hold=..."
    local root=${1%/}
    printf 'retain=%s closefb=%s vt_graphics=%s same_vt=%s adopt=%s leave=%s splash_hold=%s\n' \
        "$(_handoff_yes _handoff_retain "$root")" \
        "$(_handoff_yes _handoff_has CLOSEFB "$root/usr/lib/plymouth/renderers/drm.so")" \
        "$(_handoff_yes _handoff_vt_graphics "$root")" \
        "$(_handoff_yes _handoff_same_vt "$root")" \
        "$(_handoff_yes _handoff_adopt "$root")" \
        "$(_handoff_yes _handoff_leave "$root")" \
        "$(_handoff_yes _handoff_splash_hold "$root")"
}

# ADR 0074: the shell's layers in what `hyprctl layers` printed (plain or
# -j): the island and the rail are both listed.
e2e_shell_layers_listed() { # e2e_shell_layers_listed LAYERS: 0 when both are
    grep -qE 'namespace"?: *"?simurvan-island\b' <<<"$1" && grep -qE 'namespace"?: *"?simurvan-rail\b' <<<"$1"
}

# ADR 0074: the desktop complete, the cover gone. The cover's layer not
# being listed is not enough: it is not listed either before its window
# has drawn its first frame, and on a slow CPU the island and the rail are
# listed a second and more before that (ISO E2E run 48349861918: the guest
# said E2E-DESKTOP-SHOWN 4.19 s after the password, the cover went at
# 5.28 s; its GPU job's gles2 case took the desktop's screen mid-fade).
# The cover says itself that it has gone: it leaves
# $XDG_RUNTIME_DIR/simurvan-handoff-done as its windows close
# (HandoffCover.qml, revealed()), and a shell that finds the mark shows no
# cover at all.
e2e_desktop_complete() { # e2e_desktop_complete LAYERS RUNDIR: 0 when the island and the rail are listed, the cover is not, and the cover said it has gone
    local lay=$1 run=$2
    e2e_shell_layers_listed "$lay" && ! grep -qE 'namespace"?: *"?simurvan-cover\b' <<<"$lay" &&
        [[ -e $run/simurvan-handoff-done ]]
}

# ADR 0409: a process's resident memory in MB (VmRSS in its status, kB,
# rounded down); nothing and 1 when the process is gone or has none.
e2e_rss_mb() { # e2e_rss_mb PID: MB, or 1
    [[ $1 =~ ^[0-9]+$ ]] || return 1
    local kb
    kb=$(awk '$1 == "VmRSS:" { print $2 }' "${E2E_PROC:-/proc}/$1/status" 2>/dev/null)
    [[ $kb =~ ^[0-9]+$ ]] || return 1
    echo $((kb / 1024))
}

# ADR 0409: the first E2E-TIME shell-idle-rss-mb reading in a boot log,
# or nothing; it always succeeds, so a log without it (the guest found no
# shell to read) leaves the measure unchecked instead of stopping the
# runner (set -Eeuo pipefail).
e2e_boot_idle_mb() { # e2e_boot_idle_mb LOG: MB, or nothing
    e2e_boot_time "$1" shell-idle-rss-mb
}

# The first "E2E-TIME NAME N" reading in a boot log, or nothing; always
# succeeds, like e2e_boot_idle_mb (ADR 0409, 0411).
e2e_boot_time() { # e2e_boot_time LOG NAME: N, or nothing
    [[ -r $1 ]] || return 0
    awk -v name="$2" '{ sub(/\r+$/, ""); for (i = 1; i + 2 <= NF; i++) if ($i == "E2E-TIME" && $(i + 1) == name && $(i + 2) ~ /^[0-9]+$/) { print $(i + 2); exit } }' "$1"
}

# ADR 0411: a systemd monotonic stamp (µs from the kernel's start) in ms,
# rounded down; nothing and 1 for 0 (never reached) or anything else.
e2e_us_to_ms() { # e2e_us_to_ms US: ms, or 1
    [[ $1 =~ ^[1-9][0-9]*$ ]] || return 1
    echo $(($1 / 1000))
}

e2e_user_layers() { # e2e_user_layers USER: what USER's newest Hyprland lists (hyprctl layers), or 1
    local user=$1 run sig
    run=/run/user/$(id -u "$user" 2>/dev/null) || return 1
    sig=$(find "$run/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2)
    [[ -n $sig ]] || return 1
    runuser -u "$user" -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl layers 2>/dev/null
}

e2e_desktop_layers() { # e2e_desktop_layers USER: 0 when USER's desktop is complete (e2e_desktop_complete)
    local user=$1 lay
    lay=$(e2e_user_layers "$user") || return 1
    e2e_desktop_complete "$lay" "/run/user/$(id -u "$user" 2>/dev/null)"
}

e2e_handoff_speed() { # e2e_handoff_speed: the cover's speed line, or nothing
    local line='' _
    for _ in $(seq 1 50); do
        line=$(journalctl -b -q --no-pager -o cat -t simurvan-handoff 2>/dev/null | grep -m1 '^SIMURVAN-HANDOFF ')
        [[ -n $line ]] && break
        sleep 0.2
    done
    printf '%s\n' "$line"
}

e2e_handoff_verdict() { # e2e_handoff_verdict TSV LOG [nosplash]: PASS|MEASURE|FAIL line; 1 only for FAIL
    local tsv=$1 log=$2 mode=--held check hops='' line h missing='' verdict rc
    [[ ${3:-} == nosplash ]] && mode=--held-from-login
    check=${HANDOFF_CHECK:-$(dirname -- "${BASH_SOURCE[0]}")/check_handoff.py}
    # The guest's last word on its hops (a boot says it once).
    line=$(grep -a 'E2E-HANDOFF-HOPS ' "$log" 2>/dev/null | tail -n 1 | tr -d '\r')
    [[ -n $line ]] && hops=${line##*E2E-HANDOFF-HOPS }
    for h in "${E2E_HANDOFF_HOPS[@]}"; do
        [[ " $hops " == *" $h=yes "* ]] || missing+=" $h"
    done
    if [[ ! -s $tsv ]]; then
        verdict="not watched (no $(basename -- "$tsv"))"
        rc=1
    else
        verdict=$(python3 "$check" "$mode" "$tsv" 2>&1)
        rc=$?
    fi
    if ((rc == 0)); then
        echo "PASS boot 1 held the boot screen's frame to the desktop, no console frame (ADR 0041): $verdict; hops: ${hops:-not said}"
        return 0
    fi
    if [[ -n $missing ]]; then
        echo "MEASURE boot 1 did not hold its frame to the desktop, as expected until every hop of ADR 0041 is built (missing:$missing; ADR 0048): $verdict"
        return 0
    fi
    echo "FAIL boot 1 did not hold its frame to the desktop though every hop of ADR 0041 is built ($hops): $verdict"
    return 1
}

# ADR 0074: Return to the desktop's first complete frame on the CI VM,
# measured by the guest (the cover's speed line). The third-party distro (4.6) takes about
# 7.5 s to its wallpaper and 8.5 s to its dock on real hardware (Saman's
# recording, 2026-12-09); main took 3.6 to 4.2 s from the password typed
# to the shell's layers on the CI VM before ADR 0074 (ISO E2E runs
# 47506580623, 47508992794, 47513772777: 3.95, 4.15, 3.63 s). The gate is
# set just above that and lowered as the measured number falls (ADR 0074,
# "Measured").
#
# Per runner CPU class, as the install's budget is (ADR 0051): the VM runs
# on the host's CPU (-cpu host) and draws in software, so the same tree
# takes nearly twice as long on one class as on another. ISO E2E runs
# 48318704876 (AMD EPYC 9V45) and 48349861918 (AMD EPYC 7763), the same
# installed system (their difference is the live ISO's handover only):
# 3330 against 5284 ms, every step of the desktop's start 1.76 to 1.89
# times slower on the 7763 (compositor 1672/3163, shell 1747/3276, island
# 1747/3276, rail 1713/3209, wallpaper 2565/4505 ms). Each class's gate is
# ADR 0074's rule applied to that class's first run of this tree: its
# number plus 25 %, rounded up to 250 ms; lowered with three runs under
# it, raised only with the run that made it necessary (ADR 0074, amendment
# "a gate per runner CPU class"). AMD EPYC 9V74 (ADR 0305): its first run
# of this tree, ISO E2E run 51566237201 attempt 2 on 64467d3, 4636 ms →
# 6000 ms. A class not listed, or a run whose CPU
# was not logged, is held to E2E_ENTER_GATE_MS (4500).
E2E_ENTER_GATE_MS=${E2E_ENTER_GATE_MS:-4500}
declare -gA E2E_ENTER_GATES_MS=(
    ["amd epyc 9v45"]=4250
    ["amd epyc 7763"]=6750
    ["amd epyc 9v74"]=6000
)

e2e_enter_gate() { # e2e_enter_gate [TIMINGS]: "MS<TAB>the CPU class it is for", from TIMINGS's cpu row (tests/ci/host-cpu.sh)
    local timings=${1:-} class='' key
    [[ -n $timings && -r $timings ]] &&
        class=$(awk -F'\t' '$1 == "cpu" { print $2; exit }' "$timings" 2>/dev/null)
    class=$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"$class")
    key=${class,,}
    if [[ -n $key && -n ${E2E_ENTER_GATES_MS[$key]:-} ]]; then
        printf '%s\t%s\n' "${E2E_ENTER_GATES_MS[$key]}" "$class"
    elif [[ -n $key ]]; then
        printf '%s\t%s\n' "$E2E_ENTER_GATE_MS" "$class, a class with no gate of its own"
    else
        printf '%s\t%s\n' "$E2E_ENTER_GATE_MS" "any CPU class (none logged)"
    fi
}

e2e_login_verdict() { # e2e_login_verdict TSV LOG [TIMINGS]: PASS|FAIL line; 1 for FAIL. TIMINGS: the run's timings.tsv, whose cpu row picks the gate
    local tsv=$1 log=$2 timings=${3:-} check picture rc ms problems='' gate gate_for
    IFS=$'\t' read -r gate gate_for < <(e2e_enter_gate "$timings")
    check=${HANDOFF_CHECK:-$(dirname -- "${BASH_SOURCE[0]}")/check_handoff.py}
    if [[ ! -s $tsv ]]; then
        picture="not watched (no $(basename -- "$tsv"))"
        rc=1
    else
        picture=$(python3 "$check" --login "$tsv" 2>&1)
        rc=$?
    fi
    ((rc == 0)) || problems+=" the screen: $picture;"
    ms=$(grep -aoE 'E2E-TIME enter-to-desktop [0-9]+' "$log" 2>/dev/null | tail -n 1 | grep -oE '[0-9]+$')
    if [[ -z $ms ]]; then
        problems+=" the guest never said how long Return to the desktop took (no E2E-TIME enter-to-desktop);"
    elif ((ms > gate)); then
        problems+=" Return to the desktop took $ms ms, over the gate of $gate ms ($gate_for);"
    fi
    if [[ -n $problems ]]; then
        echo "FAIL boot 1's login is not one fast picture (ADR 0074):$problems"
        return 1
    fi
    echo "PASS boot 1's login: one picture from Return to the desktop in $ms ms (gate $gate ms, $gate_for; ADR 0074): $picture"
    return 0
}
