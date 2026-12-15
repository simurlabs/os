#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ and backticks, as the files hold them
# The login screen's launcher (system/usr/share/simurvan/bin/greeter, ADR 0014,
# ADR 0036) with stand-ins for Hyprland, hyprctl, qs, agreety and the
# journal: the graphical greeter runs when it can, every failure ends at the
# text login, never at nothing, and a greeter that runs but shows nothing
# is caught by the watchdog, retried once in software and remembered for
# that GPU only.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
GREETER=$ROOT/system/usr/share/simurvan/bin/greeter
CLIENT_ENV=$ROOT/system/usr/share/simurvan/bin/client-env
GREETER_LUA=$ROOT/system/usr/share/simurvan/greeter/hyprland.lua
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
# Hyprland: writes its instance as greeter/hyprland.lua does, keeps its own
# environment, then as HYPR_MODE says: "draws" (the greeter's layer is
# there, then a login ends it with $HYPR_RC), "nothing" (runs, shows
# nothing, until stopped), "quiet" (ends with 0, never shown).
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/hyprland-args"
env | sort >"$WORK/hyprland-env"
echo sig-1 >"$SIMURVAN_GREETER_STATE/instance"
case ${HYPR_MODE:-draws} in
    draws)
        touch "$WORK/drawn"
        sleep 0.7
        [[ -n ${HYPR_GREETER_FAILS:-} ]] && echo 1 >"$SIMURVAN_GREETER_STATE/failed"
        # ADR 0074: a login; Quickshell ends with its compositor.
        [[ -n ${HYPR_LAUNCHED:-} ]] && touch "$SIMURVAN_GREETER_STATE/launched"
        exit "${HYPR_RC:-0}"
        ;;
    nothing)
        trap 'echo TERM >"$WORK/hyprland-stopped"; exit 0' TERM
        while :; do sleep 0.1; done
        ;;
    quiet) exit 0 ;;
    # ADR 0076: the login screen draws 0.3 s after the greeter first looked,
    # and says so through the pipe as Greeter.qml does ("pokes"), or not
    # ("late"); then a login ends it.
    pokes | late)
        sleep 0.15
        touch "$WORK/drawn"
        date +%s.%N >"$WORK/drawn-at"
        if [[ $HYPR_MODE == pokes ]]; then
            sh -c "$GREETER_POKE" sh "$SIMURVAN_GREETER_STATE/wake"
        fi
        sleep 1.2
        exit 0
        ;;
    # A GPU with no OpenGL ES 3.0: Hyprland's own assertion (0.57.2).
    gles)
        echo '[CRITICAL] Critical error thrown: EGL: failed to create a context with either GLES3.2 or 3.0'
        exit 134
        ;;
esac
S
cat >"$bin/hyprctl" <<'S'
#!/usr/bin/env bash
[[ $HYPRLAND_INSTANCE_SIGNATURE == sig-1 ]] || exit 1
case $* in
    "-j layers")
        if [[ -e $WORK/drawn ]]; then
            echo '{"Virtual-1":{"levels":{"3":[{"address":"0x1","namespace": "simurvan-greeter"}]}}}'
        else
            echo '{"Virtual-1":{"levels":{}}}'
        fi
        ;;
    "-j clients") echo '[]' ;;
esac
S
printf '#!/bin/sh\nexit 0\n' >"$bin/qs"
# agreety prints /etc/issue on stdout (ADR 0050: the greeter sends that
# to /dev/null and prints its own note on stderr first).
cat >"$bin/agreety" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/agreety-args"
echo agreety >>"$WORK/order"
echo 'Arch Linux{PRETTY_NAME} (tty1)'
S
# busctl (ADR 0049): the text login asks logind for tty1's text mode
# first; BUSCTL_FAILS makes it fail (no logind, no session).
cat >"$bin/busctl" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/busctl-args"
echo busctl >>"$WORK/order"
[[ -z ${BUSCTL_FAILS:-} ]]
S
# systemd-cat: runs the command after --; without one, keeps what it reads.
cat >"$bin/journal" <<'S'
#!/usr/bin/env bash
tag=
while (($#)); do
    case $1 in
        -t) tag=$2; shift 2 ;;
        -p) echo "$2" >>"$WORK/journal-priority"; shift 2 ;;
        --) shift; exec "$@" ;;
        *) shift ;;
    esac
done
while IFS= read -r l; do echo "$tag: $l" >>"$WORK/journal"; done
S
# client-env and login-fallback from the checkout (installed 755; 644 here).
printf '#!/bin/sh\nexec bash %q "$@"\n' "$CLIENT_ENV" >"$bin/client-env"
printf '#!/bin/sh\nexec bash %q "$@"\n' "$ROOT/system/usr/share/simurvan/bin/login-fallback" >"$bin/login-fallback"
printf '#!/bin/sh\nexec bash %q "$@"\n' "$ROOT/system/usr/share/simurvan/bin/leave-frame" >"$bin/leave-frame"
# simurvan (ADR 0135): `config get` answers FAKE_MOTION, exits FAKE_RC.
cat >"$bin/simurvan" <<'S'
#!/usr/bin/env bash
echo "$*" >"$WORK/simurvan-args"
[[ -n ${FAKE_MOTION:-} ]] && echo "$FAKE_MOTION"
exit "${FAKE_RC:-0}"
S
echo 'quiet splash' >"$work/cmdline"
chmod +x "$bin"/*

run() { # run [VAR=value...]: the launcher with the stand-ins
    rm -f -- "$work/hyprland-args" "$work/agreety-args" "$work/hyprland-env" "$work/drawn" "$work/hyprland-stopped" "$work/journal" "$work/journal-priority" \
        "$work/busctl-args" "$work/order" "$work/login/state" "$work/simurvan-args"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/run" HOME=/ \
        SIMURVAN_SYS="$work/sys" SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_JOURNAL=journal \
        SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" SIMURVAN_LOGIN_FALLBACK_CMD="$bin/login-fallback" \
        SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" SIMURVAN_CMDLINE="$work/cmdline" \
        SIMURVAN_LOGIN_RUN="$work/login" SIMURVAN_E2E_DIR="$work/e2e" SIMURVAN_GREETER_WAIT=2 SIMURVAN_GREETER_CARD_WAIT=1 \
        SIMURVAN_MACHINE_CONFIG="$work/machine.toml" "$@" bash "$GREETER" \
        >"$work/stdout" 2>"$work/stderr"
}
gpu() { # gpu DRIVER VENDOR DEVICE: card0 of the fake machine
    rm -rf -- "$work/sys"
    mkdir -p "$work/sys/class/drm/card0/device" "$work/sys/class/drm/card0-Virtual-1" "$work/sys/bus/pci/drivers/$1"
    ln -s "$work/sys/bus/pci/drivers/$1" "$work/sys/class/drm/card0/device/driver"
    echo "$2" >"$work/sys/class/drm/card0/device/vendor"
    echo "$3" >"$work/sys/class/drm/card0/device/device"
}
in_env() { grep -qx -- "$1" "$work/hyprland-env"; }
no_env() { ! grep -q -- "^$1=" "$work/hyprland-env"; }
# The text login, with tty1 put back in text mode first (ADR 0049: greetd
# keeps the boot screen's graphics mode): logind's TakeControl on this
# session, before agreety.
text_login() {
    grep -qx -- '--cmd /usr/share/simurvan/bin/text-session' "$work/agreety-args" &&
        grep -qx -- 'call org.freedesktop.login1 /org/freedesktop/login1/session/auto org.freedesktop.login1.Session TakeControl b false' "$work/busctl-args" &&
        [[ $(tr '\n' ' ' <"$work/order") == 'busctl agreety ' ]]
}
no_text_login() { test ! -e "$work/agreety-args" -a ! -e "$work/busctl-args"; }

mkdir -p "$work/run"
gpu virtio-pci 0x1af4 0x1050
run
check "a good login: exits 0" test $? -eq 0
check "Hyprland got the greeter's config" grep -qx -- '--config /usr/share/simurvan/greeter/hyprland.lua' "$work/hyprland-args"
check "no text login" no_text_login
check "an ordinary GPU: nothing in software" no_env SIMURVAN_CLIENT_SOFTWARE
check "the greeter has a home of its own, not /" in_env "HOME=$work/run/simurvan-greeter/home"
check "0076: its caches kept from boot to boot, in its own directory" bash -c 'grep -qx "XDG_CACHE_HOME=$1/lib/cache" "$1/hyprland-env" && test -d "$1/lib/cache"' _ "$work"
check "0076: Mesa's cache bounded" in_env MESA_SHADER_CACHE_MAX_SIZE=64M
check "nothing remembered" test ! -e "$work/lib/drew-nothing" -a ! -e "$work/lib/software"

# ADR 0135 (audit UI-6): the login screen's motion follows the machine's
# appearance.reduced_motion (/etc/simurvan/system.toml); no file, nothing
# asked; a file that is not valid leaves the motion on and the login.
check "UI-6: no machine system.toml: nothing asked, motion on" bash -c 'test ! -e "$1/simurvan-args" && ! grep -q "^SIMURVAN_REDUCED_MOTION=" "$1/hyprland-env"' _ "$work"
printf 'schema_version = 1\n[appearance]\nreduced_motion = true\n' >"$work/machine.toml"
run FAKE_MOTION=true
check "UI-6: reduced_motion = true: the login screen gets SIMURVAN_REDUCED_MOTION=1" in_env SIMURVAN_REDUCED_MOTION=1
check "UI-6: ... read from the machine's file" grep -qx -- "config get --file $work/machine.toml appearance.reduced_motion" "$work/simurvan-args"
check "UI-6: ... and the login is graphical" no_text_login
run FAKE_MOTION=false
check "UI-6: reduced_motion = false: motion on" no_env SIMURVAN_REDUCED_MOTION
run FAKE_RC=1
check "UI-6: a machine system.toml that is not valid: motion on" no_env SIMURVAN_REDUCED_MOTION
check "UI-6: ... and still a graphical login" no_text_login
rm -f -- "$work/machine.toml"

# Audit UI-10: no runtime directory (pam_systemd missing from greetd's
# PAM stack). The greeter's control files (launched, failed, instance,
# wake) must never be in a directory anyone can make first: before, it
# used /tmp/simurvan-greeter, which another local user could create and
# own. Now a new private directory of its own (mktemp -d).
mkdir -p "$work/tmp"
run XDG_RUNTIME_DIR= TMPDIR="$work/tmp"
check "UI-10: no runtime directory: still a login (exits 0)" test $? -eq 0
fallback_home=$(sed -n 's/^HOME=//p' "$work/hyprland-env")
check "UI-10: ... never /tmp/simurvan-greeter ($fallback_home)" bash -c '[[ $1 == "$2"/simurvan-greeter.*/home ]]' _ "$fallback_home" "$work/tmp"
check "UI-10: ... a directory of its own, closed to others (0700)" bash -c 'test "$(stat -c %a "${1%/home}")" = 700' _ "$fallback_home"
rm -rf -- "${work:?}/tmp"
state() { [[ $(tr '\t\n' '= ' <"$work/login/state" 2>/dev/null) == "$1" ]]; }
check "this boot's login is recorded: graphical (ADR 0050)" state "login=graphical gpu=virtio-pci 0x1af4:0x1050 "
run
# ADR 0074: the greeter's Hyprland leaves its last frame (bin/leave-frame).
check "0074: its Hyprland is asked to leave its last frame" in_env SIMURVAN_LEAVE_FRAME=1
run HYPR_LAUNCHED=1 HYPR_GREETER_FAILS=1 HYPR_RC=0
check "0074: after a login, Quickshell ending with its compositor is no failure" test $? -eq 0
check "0074: ... and no text login" no_text_login
# greetd gives the greeter tty1 as its stderr: a note written there is
# drawn by the kernel's console whenever it gets the display back (between
# the login screen and the desktop), so with the journal it goes there only.
rm -f -- "$work/journal" "$work/login/state" "$work/hyprland-args" "$work/drawn" "$work/order"
script -qec "$(printf '%q ' env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/run" HOME=/ \
    SIMURVAN_SYS="$work/sys" SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_JOURNAL=journal \
    SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" SIMURVAN_LOGIN_FALLBACK_CMD="$bin/login-fallback" \
    SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" SIMURVAN_CMDLINE="$work/cmdline" \
    SIMURVAN_LOGIN_RUN="$work/login" SIMURVAN_E2E_DIR="$work/e2e" SIMURVAN_GREETER_WAIT=2 SIMURVAN_GREETER_CARD_WAIT=1 bash "$GREETER")" \
    "$work/tty" </dev/null >/dev/null 2>&1
check "the login screen's notes reach the journal" grep -q 'simurvan-greeter: the login screen is on the screen' "$work/journal"
check "... and never the VT, where the console would draw them later" bash -c '! grep -q "simurvan: " "$1"' _ "$work/tty"
echo 'quiet splash simurvan.handoff=off' >"$work/cmdline"
run
check "0074: simurvan.handoff=off: Hyprland exits as upstream's" no_env SIMURVAN_LEAVE_FRAME
check "0074: ... and the journal says why" grep -q "simurvan.handoff=off" "$work/journal"
echo 'quiet splash' >"$work/cmdline"
gpu nvidia 0x10de 0x2484
run
check "0074: NVIDIA: Hyprland exits as upstream's" no_env SIMURVAN_LEAVE_FRAME
gpu virtio-pci 0x1af4 0x1050

# ADR 0076: the greeter's Hyprland keeps the boot screen's frame until the
# login screen's layer is mapped, wherever the frame is handed on at all.
run
check "0076: its Hyprland is asked to keep the frame for the greeter's layer" in_env SIMURVAN_ADOPT_FRAME=simurvan-greeter
echo 'quiet splash simurvan.handoff=off' >"$work/cmdline"
run
check "0076: not with simurvan.handoff=off" no_env SIMURVAN_ADOPT_FRAME
echo 'quiet splash' >"$work/cmdline"
gpu nvidia 0x10de 0x2484
run SIMURVAN_ADOPT_FRAME=from-outside
check "0076: not on NVIDIA, whatever came in" no_env SIMURVAN_ADOPT_FRAME
gpu virtio-pci 0x1af4 0x1050

# ADR 0076: the caches outlive the boot, but not a GPU change, not a start
# that drew nothing, and never an old crash report.
run
mkdir -p "$work/lib/cache/qmlcache" "$work/lib/cache/hyprland"
: >"$work/lib/cache/qmlcache/greeter.qmlc"
: >"$work/lib/cache/hyprland/hyprlandCrashReport1.txt"
run
check "0076: the next start finds its caches" test -e "$work/lib/cache/qmlcache/greeter.qmlc"
check "0076: but no crash report of an earlier start (the text login reads them for a cause)" test ! -e "$work/lib/cache/hyprland/hyprlandCrashReport1.txt"
check "0076: the caches are marked with their GPU" grep -qx 'virtio-pci 0x1af4:0x1050' "$work/lib/cache-gpu"
gpu i915 0x8086 0x46a6
run
check "0076: another GPU: the caches are emptied" test ! -e "$work/lib/cache/qmlcache/greeter.qmlc" -a -d "$work/lib/cache"
check "0076: and marked with the new one" grep -qx 'i915 0x8086:0x46a6' "$work/lib/cache-gpu"
: >"$work/lib/cache/kept"
printf 'i915 0x8086:0x46a6\n' >"$work/lib/drew-nothing"
run
check "0076: the start after one that drew nothing: without caches" test ! -e "$work/lib/cache/kept"
rm -rf -- "${work:?}/lib"
gpu virtio-pci 0x1af4 0x1050
mkdir -p "$work/ro" && chmod 555 "$work/ro"
run SIMURVAN_GREETER_LIB="$work/ro/lib"
check "0076: no writable state directory: the caches in the runtime directory as before" in_env "XDG_CACHE_HOME=$work/run/simurvan-greeter/home/.cache"
check "0076: ... and the login screen still comes" no_text_login
chmod 755 "$work/ro"

# ADR 0076: "on the screen" is seen when the login screen says it drew,
# not up to half a second later. Hyprland's layer comes 0.15 s after the
# greeter first looked; the record follows the poke at once, and without a
# poke the half-second look still finds it, later. Both carry the same cost
# of the look and the record (stand-ins in bash), so they are compared.
GREETER_POKE=$(sed -n 's/.*command: \["sh", "-c", "\(.*\)", "sh", root.wakePipe\]/\1/p' "$ROOT/shell/greeter/Greeter.qml" | sed 's/\\"/"/g')

check "0076: Greeter.qml's poke is the command this test runs" test -n "$GREETER_POKE"
recorded_after() { # recorded_after: seconds from the layer to the record
    awk -v a="$(cat "$work/drawn-at")" -v b="$(date +%s.%N -r "$work/login/state")" 'BEGIN { printf "%.3f", b - a }'
}
run HYPR_MODE=pokes GREETER_POKE="$GREETER_POKE"
told=$(recorded_after)
check "0076: told by the login screen: a graphical login" state "login=graphical gpu=virtio-pci 0x1af4:0x1050 "
check "0076: ... and the pipe is gone with the wait" test ! -e "$work/run/simurvan-greeter/wake"
run HYPR_MODE=late
late=$(recorded_after)
check "0076: never told: still recorded, by the half-second look ($late s)" awk -v l="$late" 'BEGIN { exit !(l < 0.9) }'
check "0076: ... as a graphical login" state "login=graphical gpu=virtio-pci 0x1af4:0x1050 "
check "0076: told, the record comes at least 0.15 s sooner than by the look ($told s against $late s)" awk -v t="$told" -v l="$late" 'BEGIN { exit !(t + 0.15 < l) }'
: >"$work/plain"
check "0076: the poke writes only into a pipe, never makes a file" bash -c 'sh -c "$1" sh "$2/none"; test ! -e "$2/none" || exit 1; sh -c "$1" sh "$2/plain"; test ! -s "$2/plain"' _ "$GREETER_POKE" "$work"
check "0076: and never blocks on a pipe nobody reads" bash -c 'mkfifo "$2/lonely" && timeout 2 sh -c "$1" sh "$2/lonely"' _ "$GREETER_POKE" "$work"

# VMware's GPU (vmwgfx): the greeter draws in software, Hyprland does not.
gpu vmwgfx 0x15ad 0x0405
run
check "vmwgfx: the greeter's clients draw in software" in_env SIMURVAN_CLIENT_SOFTWARE=1
for v in LIBGL_ALWAYS_SOFTWARE QT_QUICK_BACKEND GSK_RENDERER; do
    check "vmwgfx: Hyprland itself never gets $v" no_env "$v"
done
check "vmwgfx: drawn, no text login" no_text_login
gpu virtio-pci 0x1af4 0x1050

run HYPR_RC=3
check "Hyprland failing: the text login" text_login
check "says why" grep -q 'Hyprland exited with 3' "$work/stderr"
check "in the journal too" grep -q '^simurvan-greeter: the graphical login could not start (Hyprland exited with 3)' "$work/journal"
# ADR 0050: the text login's screen says why, names the GPU and how to
# report it, instead of agreety's half-expanded /etc/issue.
check "recorded as a text login, with why" state "login=text reason=Hyprland exited with 3 gpu=virtio-pci 0x1af4:0x1050 "
check "the screen says why and names the GPU" grep -qxF 'Why: Hyprland exited with 3 (GPU: virtio-pci 0x1af4:0x1050)' "$work/stderr"
check "and how to report it, in one line" grep -qxF 'Report it: log in, run simurvan doctor, send to github.com/simurlabs/os/issues' "$work/stderr"
check "agreety's issue line is not shown" bash -c '! grep -q PRETTY_NAME "$1/stdout" "$1/stderr"' _ "$work"
check "no terminal escapes when it is no terminal" bash -c '! grep -q $'"'"'\033'"'"' "$1/stderr"' _ "$work"

run HYPR_RC=3 BUSCTL_FAILS=1
check "no logind to ask for text mode: still the text login" grep -qx -- '--cmd /usr/share/simurvan/bin/text-session' "$work/agreety-args"

run HYPR_GREETER_FAILS=1
check "the greeter failing: the text login" text_login

run
check "the next start tries the graphical login again" no_text_login

run HYPR_MODE=quiet
check "a greeter that ends before it is on the screen: the text login" text_login

# The watchdog: a greeter that runs and shows nothing.
t0=$SECONDS
run HYPR_MODE=nothing
check "drew nothing: the text login" text_login
check "within the wait and a short stop ($((SECONDS - t0)) s)" test $((SECONDS - t0)) -le 8
check "Hyprland was stopped first" test -e "$work/hyprland-stopped"
check "the journal names the GPU" grep -qx 'simurvan-greeter: the graphical login drew nothing (GPU: virtio-pci 0x1af4:0x1050)' "$work/journal"
check "remembered for the next start" grep -qx 'virtio-pci 0x1af4:0x1050' "$work/lib/drew-nothing"
check "not yet as software" test ! -e "$work/lib/software"

run
check "the next start: once more in software" in_env SIMURVAN_CLIENT_SOFTWARE=1
check "says so" grep -q 'drew nothing at its last start (GPU: virtio-pci 0x1af4:0x1050); trying once more with software rendering' "$work/journal"
check "it drew: kept for this GPU" grep -qx 'virtio-pci 0x1af4:0x1050' "$work/lib/software"
check "and the retry is over" test ! -e "$work/lib/drew-nothing"
check "Hyprland still never draws in software" no_env LIBGL_ALWAYS_SOFTWARE

run
check "kept: the start after that is in software too" in_env SIMURVAN_CLIENT_SOFTWARE=1
check "without a retry" test ! -e "$work/lib/drew-nothing"

gpu i915 0x8086 0x46a6
run
check "a new GPU: drawn with it again" no_env SIMURVAN_CLIENT_SOFTWARE
check "the old GPU's memory is gone" test ! -e "$work/lib/software"
check "and the journal says why" grep -q 'the GPU changed (was: virtio-pci 0x1af4:0x1050; now: i915 0x8086:0x46a6)' "$work/journal"

# ADR 0159 (audit RX-UI-4): one start that drew nothing (slow after the
# caches were emptied, or a broken update) kept software for this GPU until
# the GPU changed. A package transaction now empties the verdict with the
# caches: the pacman hook's own command, run on this test's directory.
HOOK=$ROOT/system/usr/share/libalpm/hooks/90-simurvan-greeter-cache.hook
run HYPR_MODE=nothing
run
check "software kept for this GPU after a retry that drew" grep -qx 'i915 0x8086:0x46a6' "$work/lib/software"
read -ra hook_argv <<<"$(sed -n 's/^Exec = //p' "$HOOK")"
"${hook_argv[@]//\/var\/lib\/simurvan\/greeter/$work/lib}"
run
check "after a package transaction the login screen draws with the GPU again" no_env SIMURVAN_CLIENT_SOFTWARE
check "... and, drawn, nothing is remembered" test ! -e "$work/lib/software" -a ! -e "$work/lib/drew-nothing"
printf 'i915 0x8086:0x46a6\n' >"$work/lib/drew-nothing"
"${hook_argv[@]//\/var\/lib\/simurvan\/greeter/$work/lib}"
run
check "a retry still due is dropped too: the GPU first, not software" no_env SIMURVAN_CLIENT_SOFTWARE

# Nothing drawn, then nothing in software either: software is kept and
# every start still ends at a login.
run HYPR_MODE=nothing
run HYPR_MODE=nothing
check "the retry drew nothing either: the text login" text_login
check "software is kept for that GPU" grep -qx 'i915 0x8086:0x46a6' "$work/lib/software"
check "no retry left" test ! -e "$work/lib/drew-nothing"
rm -rf -- "${work:?}/lib"

# A state directory it cannot write: still a login.
mkdir -p "$work/ro" && chmod 555 "$work/ro"
run HYPR_MODE=nothing SIMURVAN_GREETER_LIB="$work/ro/lib"
check "an unwritable memory: still the text login" text_login
chmod 755 "$work/ro"

# A greeter that hangs (the ISO E2E's switch): no login recorded, which is
# what simurvan-login-watch.service acts on.
mkdir -p "$work/e2e" && : >"$work/e2e/greeter-hangs"
timeout 3 bash -c "$(declare -f run); work=$work bin=$bin GREETER=$GREETER run" >/dev/null 2>&1
check "a hanging greeter (test switch): it hangs, nothing recorded, no Hyprland" \
    test $? -eq 124 -a ! -e "$work/login/state" -a ! -e "$work/hyprland-args"
rm -rf -- "${work:?}/e2e"

# ADR 0052: the display causes, and a GPU driver that binds late.
gpu virtio-pci 0x1af4 0x1050
rm -rf -- "${work:?}/lib"
run HYPR_MODE=gles
check "no OpenGL ES 3.0: the text login" text_login
check "Hyprland's words are kept for it" grep -qF 'failed to create a context with either GLES3.2 or 3.0' "$work/run/simurvan-greeter/hyprland.log"
check "and still go to the journal" grep -qF 'simurvan-greeter-hyprland: [CRITICAL] Critical error thrown: EGL: failed to create a context' "$work/journal"
check "recorded with its display cause, as the crash it is" state "login=text reason=Hyprland exited with 134 (killed by SIGABRT: it crashed) cause=gles-below-3 gpu=virtio-pci 0x1af4:0x1050 "
check "a crash is at the journal's error priority" grep -qx err "$work/journal-priority"
check "the screen says what the next start does" grep -qxF "This GPU cannot draw the desktop: it has no OpenGL ES 3.0. From the next" "$work/stderr"
check "the journal names the crash and the cause" grep -q 'could not start (Hyprland exited with 134 (killed by SIGABRT: it crashed)), display cause: gles-below-3; text login' "$work/journal"
run HYPR_RC=3
check "an ordinary failure has no display cause" state "login=text reason=Hyprland exited with 3 gpu=virtio-pci 0x1af4:0x1050 "
check "and is no crash" bash -c '! grep -q crashed "$1/journal" && ! grep -qx err "$1/journal-priority"' _ "$work"
check "and no word on the next start" bash -c '! grep -q "basic mode" "$1/stderr"' _ "$work"

rm -rf -- "$work/sys" && mkdir -p "$work/sys/class/drm"
t0=$SECONDS
run
check "no display device: the text login after the card wait" text_login
check "within it ($((SECONDS - t0)) s)" test $((SECONDS - t0)) -le 4
check "Hyprland was never started" test ! -e "$work/hyprland-args"
check "recorded: no display" state "login=text reason=no display device (no DRM card) after 1 s cause=no-display gpu=none "
check "the screen says what the next start does" grep -qxF "The GPU's driver left no picture on this screen. From the next start the" "$work/stderr"

# The card comes 1 s late (a driver that binds late): the login screen.
( sleep 1; mkdir -p "$work/sys/class/drm/card0/device" ) &
run SIMURVAN_GREETER_CARD_WAIT=5
wait
check "a late display device: the graphical login" no_text_login
check "the journal says it waited" grep -q 'simurvan-greeter: no display device yet (no DRM card): waiting up to 5 s' "$work/journal"
check "and that it came" grep -q 'simurvan-greeter: a display device appeared' "$work/journal"

# The E2E's switch: OpenGL ES 2.0 for the greeter's Hyprland, never on
# the firmware's framebuffer.
mkdir -p "$work/e2e" && : >"$work/e2e/gles2-only"
gpu bochs-drm 0x1234 0x1111
run
check "gles2-only: Hyprland gets Mesa's override" in_env MESA_GLES_VERSION_OVERRIDE=2.0
gpu simple-framebuffer "" ""
run
check "gles2-only on the firmware's framebuffer: no override" no_env MESA_GLES_VERSION_OVERRIDE
rm -rf -- "${work:?}/e2e"

rm "$bin/qs"
run
check "quickshell missing: the text login" text_login
check "without starting Hyprland" test ! -e "$work/hyprland-args"

# The greeter's Hyprland must leave when the greeter does: since Hyprland
# 0.55 `hyprctl dispatch` takes a Lua dispatcher, and the bare word exit
# is an error that leaves a black screen instead of the text login.
check "the greeter's Hyprland exits with a Lua dispatcher" grep -qF 'hyprctl dispatch \"hl.dsp.exit()\"' "$GREETER_LUA"
no_bare_exit() { ! grep -qE 'hyprctl dispatch (exit|\\"exit)' "$GREETER_LUA"; }
check "never with the bare word" no_bare_exit
check "qs starts through client-env" grep -qF '/usr/share/simurvan/bin/client-env "' "$GREETER_LUA"
check "qs's output goes to the journal" grep -qF 'systemd-cat -t simurvan-greeter-qs -- /usr/share/simurvan/bin/client-env' "$GREETER_LUA"
check "the instance is written for the watchdog" grep -qF '$SIMURVAN_GREETER_STATE/instance' "$GREETER_LUA"
check "the greeter's layer is the one the watchdog looks for" grep -qF 'WlrLayershell.namespace: "simurvan-greeter"' "$ROOT/shell/greeter/Greeter.qml"

# ADR 0040: one night from the boot screen to the login screen. The
# console's colour 0 (the kernel's command line, as the installer and the
# machine state write it) and the greeter's Hyprland background are the
# same colour, the boot screen's (one flat Zafaran night since ADR 0070, so
# the middle of its gradient is that colour); the greeter's window is
# transparent and rises over it.
STATE_RS=$ROOT/crates/simurvan-system/src/state.rs
STEPS_RS=$ROOT/crates/simurvan-install-core/src/steps.rs
SCRIPT=$ROOT/system/usr/share/simurvan/boot/plymouth/simurvan.script
# The first of each in state.rs is the current fact; the ones after it are
# RETIRED_PARAMS, the night before ADR 0070.
night=$(printf '%02x%02x%02x' "$(grep -m1 -oP '^ +"vt\.default_red=\K[0-9]+(?=",$)' "$STATE_RS")" \
    "$(grep -m1 -oP '^ +"vt\.default_grn=\K[0-9]+(?=",$)' "$STATE_RS")" "$(grep -m1 -oP '^ +"vt\.default_blu=\K[0-9]+(?=",$)' "$STATE_RS")")
check "the machine state gives the console's colour 0, Zafaran night (ADR 0070)" test "$night" = 1a1d24
for p in vt.default_red=26 vt.default_grn=29 vt.default_blu=36; do
    check "the installer's command line has $p" grep -qE "pub const QUIET: &str = \".* $p( |\")" "$STEPS_RS"
done
check "the greeter's Hyprland shows the same night" grep -qF "background_color = \"rgb($night)\"" "$GREETER_LUA"
# Within 1 of it on each channel (the script's colours are fractions).
near_middle() {
    python3 - "$SCRIPT" "$night" <<'PY'
import re
import sys

text = open(sys.argv[1]).read()
top = [float(v) for v in re.search(r"SetBackgroundTopColor\(([^)]*)\)", text).group(1).split(",")]
bottom = [float(v) for v in re.search(r"SetBackgroundBottomColor\(([^)]*)\)", text).group(1).split(",")]
night = bytes.fromhex(sys.argv[2])
sys.exit(0 if all(abs((t + b) / 2 * 255 - n) <= 1 for t, b, n in zip(top, bottom, night)) else 1)
PY
}
check "the night is the middle of the boot screen's gradient" near_middle
check "the greeter's window is transparent over it" grep -qF 'color: "transparent"' "$ROOT/shell/greeter/Greeter.qml"
check "and its background rises with the rest" grep -qF 'id: face' "$ROOT/shell/greeter/Greeter.qml"

# ADR 0040, decision 6: before Plymouth quits, the console's framebuffer is
# painted the same night (console-night, from plymouth-quit.service), so
# the console never shows an unpainted, all-zero buffer.
NIGHT_SH=$ROOT/system/usr/share/simurvan/bin/console-night
QUIT_CONF=$ROOT/system/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-night.conf
check "console-night's pixel is the night, XRGB8888 (blue, green, red, unused)" \
    test "$(bash "$NIGHT_SH" --pixel | cut -c1-6)" = "${night:4:2}${night:2:2}${night:0:2}"
check "Plymouth's quit paints it first, and never fails for it" grep -qx 'ExecStartPre=-/usr/share/simurvan/bin/console-night' "$QUIT_CONF"
nwork=$(mktemp -d)
fbsys=$nwork/sys/class/graphics/fb0
mkdir -p -- "$fbsys" "$nwork/gpu/drm/card0"
# A DRM driver's framebuffer: its device has a DRM card (audit UI-15:
# console-night paints no other; tests/boot_screen_test.sh has the rest).
ln -s -- "$nwork/gpu" "$fbsys/device"
paint() { # paint <bpp> <w,h> <stride>: run console-night on a stand-in framebuffer
    printf '%s\n' "$1" >"$fbsys/bits_per_pixel"
    printf '%s\n' "$2" >"$fbsys/virtual_size"
    printf '%s\n' "$3" >"$fbsys/stride"
    : >"$nwork/fb0"
    SIMURVAN_SYS=$nwork/sys SIMURVAN_FB=$nwork/fb0 bash "$NIGHT_SH"
}
paint 32 640,400 2560
check "a 32-bit framebuffer is painted whole (stride x height)" test "$(stat -c %s "$nwork/fb0")" = $((2560 * 400))
check "every pixel is the night" python3 -c '
import sys
d = open(sys.argv[1], "rb").read()
sys.exit(0 if d and all(d[i:i + 3] == bytes.fromhex(sys.argv[2]) for i in range(0, len(d), 4)) else 1)' \
    "$nwork/fb0" "${night:4:2}${night:2:2}${night:0:2}"
paint 32 640,400 2600
check "a padded stride is covered too" test "$(stat -c %s "$nwork/fb0")" = $((2600 * 400))
paint 16 640,400 1280
check "a 16-bit framebuffer is left alone" test ! -s "$nwork/fb0"
paint 32 640,400 100
check "a stride shorter than a row is left alone" test ! -s "$nwork/fb0"
rm -f -- "$nwork/fb0"
check "no framebuffer: nothing written, no failure" env "SIMURVAN_SYS=$nwork/sys" "SIMURVAN_FB=$nwork/fb0" bash "$NIGHT_SH"
check "and nothing created" test ! -e "$nwork/fb0"
rm -rf -- "$nwork"

# ADR 0072: the login screen is the boot screen carried on. Its palette is
# the boot screen's (one copy, shell/greeter/Zafaran.js), the same colours
# as simurvan.script, make-boot-art.py, the greeter's Hyprland and the
# E2E's night; nothing but the Simurgh and its field is on it.
Z=$ROOT/shell/greeter/Zafaran.js
GQ=$ROOT/shell/greeter/Greeter.qml
ART=$ROOT/packaging/art/make-boot-art.py
zcol() { grep -oP "^var $1 = \"#\K[0-9A-F]{6}(?=\";)" "$Z"; }
check "the login screen's night is the boot screen's" test "$(zcol night | tr A-F a-f)" = "$night"
check "its saffron is the bird's (make-boot-art.py)" grep -q "^SAFFRON = (0x$(zcol saffron | cut -c1-2), 0x$(zcol saffron | cut -c3-4), 0x$(zcol saffron | cut -c5-6))" "$ART"
check "its gilt is the bird's light (make-boot-art.py)" grep -q "^GILT = (0x$(zcol gilt | cut -c1-2), 0x$(zcol gilt | cut -c3-4), 0x$(zcol gilt | cut -c5-6))" "$ART"
check "its ember is the ember hairline's (make-boot-art.py)" grep -q "^EMBER = (0x$(zcol ember | cut -c1-2), 0x$(zcol ember | cut -c3-4), 0x$(zcol ember | cut -c5-6))" "$ART"
check "0074: the desktop's compositor shows the same night (simurvan theme render hyprland)" grep -qx "pub const COMPOSITOR_NIGHT: &str = \"$(zcol night)\";" "$ROOT/crates/simurvan-theme/src/render.rs"
check "the E2E's night is the same" grep -qx "NIGHT = ($((16#${night:0:2})), $((16#${night:2:2})), $((16#${night:4:2})))  # ADR 0040, 0070: the console's colour 0, the greeter's background" "$ROOT/tests/e2e/check_handoff.py"
check "the screen is the night, the Simurgh and its field" bash -c 'grep -qF "color: Z.night" "$1" && grep -q "^ *Simurgh {" "$1" && grep -q "^ *Hairline {" "$1"' _ "$GQ"
for gone in SystemClock hostname 'Libron' 'Repeater {' poweroff reboot 'qs.components'; do
    check "nothing else on the login screen: no $gone" bash -c '! grep -qF -- "$2" "$1"' _ "$GQ" "$gone"
done
# ADR 0072, 2026-12-10 (Saman): the Simurgh and one quiet field, nothing
# else: no lock glyph, no eye to click. Tab still shows the password.
for glyph in lock eye eye-off; do
    check "no $glyph on the login screen" bash -c '! grep -qF "art/$2.png" "$1" && [ ! -e "$3/$2.png" ]' _ "$ROOT/shell/greeter/Hairline.qml" "$glyph" "$ROOT/shell/greeter/art"
done
check "no place for a lock or an eye in the layout" bash -c '! grep -qE "lockX|eyeX|iconY" "$1" "$2"' _ "$ROOT/shell/greeter/Zafaran.js" "$ROOT/shell/greeter/Hairline.qml"
check "nothing to click on the field" bash -c '! grep -q "MouseArea" "$1"' _ "$ROOT/shell/greeter/Hairline.qml"
check "Tab still shows the password and hides it again" grep -qF 'field.revealed = !field.revealed;' "$ROOT/shell/greeter/Hairline.qml"
# ADR 0077: the entrance. Light drawn along the bird's own lines over the
# boot screen's picture, the wings settle, then the breath; the login
# screen's bird only, never the cover's.
SQ=$ROOT/shell/greeter/Simurgh.qml
check "0077: the login screen's bird enters" grep -qF 'entrance: true' "$GQ"
check "0077: the desktop's cover's bird does not" bash -c '! grep -qF "entrance:" "$1" && ! grep -qF "entrance:" "$2"' _ "$ROOT/shell/greeter/HandoffCover.qml" "$ROOT/shell/greeter/CoverScene.qml"
check "0077: its light is one image per band of the bird's lines (art/trace-00..15.png, pinned)" bash -c 'for i in $(seq -w 0 15); do f=shell/greeter/art/trace-$i.png; [ -s "$1/$f" ] && grep -qF "  $f" "$1/packaging/art/boot-art.sha256" || exit 1; done' _ "$ROOT"
check "0077: drawn by make-boot-art.py from the bird's own shape" bash -c 'grep -qF "def trace_turns(alpha" "$1" && grep -qF "trace_art(bird[\"simurgh.png\"])" "$1"' _ "$ART"
# HARD RULE (Saman, 2026-12-10): the entrance costs the login nothing. The
# field takes keys from the first frame: nothing that opens it or gives it
# the keyboard waits for the entrance; Return ends the entrance in that
# frame (the phase leaves idle, breathing goes false, stopEntrance).
check "0077: input accepted during the entrance (the field never waits for it)" bash -c '! grep -qiE "entr(ance|ing)|front" "$1" && grep -qF "open: root.phase === \"idle\" && (root.user !== null || root.askingName)" "$2" && grep -qF "focus: win.primary" "$2"' _ "$ROOT/shell/greeter/Hairline.qml" "$GQ"
check "0077: Return ends the entrance at once" bash -c 'grep -qF "onBreathingChanged: if (!breathing) stopEntrance()" "$1" && sed -n "/function stopEntrance() {/,/^    }/p" "$1" | grep -qF "front = -1;" && ! grep -qE "Behavior on (front|fold)" "$1"' _ "$SQ"
check "0077: the entrance loads off the first frame's way, and starts once every band is ready" bash -c 'grep -qF "asynchronous: true" "$1" && grep -qF "++trace.ready === bird.traceBands" "$1"' _ "$SQ"
check "0077: reduced motion is static (no band, no entrance)" bash -c 'grep -qF "model: bird.entrance && !bird.still ? bird.traceBands : 0" "$1" && grep -qF "visible: bird.front > -1" "$1"' _ "$SQ"
check "0077: no breath while it enters, so the breath starts from rest" grep -qF 'running: !bird.still && bird.breathing && !bird.held && !bird.entering' "$SQ"
check "the bird and the field on one screen only" bash -c '[ "$(grep -c "visible: win.primary" "$1")" -eq 2 ]' _ "$GQ"
# ADR 0160: that screen, and the desktop's cover's, is Screens.js's
# choice (tests/shell_logic_test.sh runs it): another screen than the
# laptop's own panel when one is on, then the one at the top left.
check "that screen is Screens.js's choice, on the login screen and the cover alike" bash -c 'for f in "$@"; do grep -qxF "    readonly property var primaryScreen: Screens.primary(Quickshell.screens)" "$f" && grep -qxF "import \"Screens.js\" as Screens" "$f" || exit 1; done' _ "$GQ" "$ROOT/shell/greeter/HandoffCover.qml"
# ADR 0074: from Return to the desktop, one picture, as fast as greetd goes.
HL=$ROOT/shell/greeter/Hairline.qml
COVER=$ROOT/shell/greeter/HandoffCover.qml
check "0074: no light spreads into the theme's base any more" bash -c '! grep -qF "Theme.base" "$1"' _ "$GQ"
check "0074: from Return on the field is the progress line" grep -qF 'readonly property bool going: phase === "auth" || phase === "launching"' "$HL"
check "0074: the line is the track at rest, filled by progress" bash -c 'grep -qF "H.trackWidth(field.layout)" "$1" && grep -qF "width: Math.round(line.width * field.progress)" "$1"' _ "$HL"
check "0074: the feathers go with the field" grep -qF "opacity: field.going ? 0 : 1" "$HL"
check "0074: the bird holds still and gilt, as the cover draws it" bash -c 'grep -qF "held: root.phase === \"launching\"" "$1" && grep -qF "held: true" "$2" && grep -qF "CoverScene {" "$4" && ! grep -q "rising" "$3"' _ "$GQ" "$ROOT/shell/greeter/CoverScene.qml" "$ROOT/shell/greeter/Simurgh.qml" "$ROOT/shell/greeter/CoverFace.qml"
check "0074: greetd gets the session at once, with when Return was pressed" grep -qF 'interval: 1
        onTriggered: Greetd.launch(["/usr/share/simurvan/bin/session"], ["SIMURVAN_ENTER_AT=" + Math.round(root.enterAt)], false)' "$GQ"
check "0074: Quickshell does not quit by itself (its window stays mapped)" grep -qF '], false)' "$GQ"
check "0074: once greetd took it, the greeter marks the login and its Hyprland exits" bash -c 'grep -qF "function onLaunched() {" "$1" && grep -qF "touch \\\"\$SIMURVAN_GREETER_STATE/launched\\\"; exec hyprctl dispatch '"'"'hl.dsp.exit()'"'"'" "$1"' _ "$GQ"
check "0074: Return is when the clock starts" grep -qF 'enterAt = Date.now();' "$GQ"
check "0074: a wrong password empties the line again" bash -c 'grep -A6 "function fail(text)" "$1" | grep -qF "progress = 0;"' _ "$GQ"
LUA=$ROOT/system/usr/share/simurvan/greeter/hyprland.lua
check "0074: Quickshell ending after a login is no failure (hyprland.lua)" grep -qF '[ -e \"$SIMURVAN_GREETER_STATE/launched\" ] || echo' "$LUA"
check "0074: nor for bin/greeter, which clears the mark at its start" bash -c 'grep -qF "rm -f -- \"\$run/failed\" \"\$run/instance\" \"\$run/launched\"" "$1" && grep -A3 "^rc=\$?" "$1" | grep -qF "if [[ -e \$run/launched ]]; then"' _ "$ROOT/system/usr/share/simurvan/bin/greeter"
check "the field: Tab shows and hides the password" grep -qF 'if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {' "$ROOT/shell/greeter/Hairline.qml"
# Audit UI-5: a username asked for is shown as typed; a password only with
# Tab (tests/greeter_keys_test.sh: nothing typed for one is kept for the other).
check "the field never shows the password but when asked" grep -qF 'echoMode: field.revealed || field.askingName ? TextInput.Normal : TextInput.Password' "$ROOT/shell/greeter/Hairline.qml"
# Audit LOGIN-TAB: a password shown with Tab is shown for that attempt
# only. tests/greeter_keys_test.sh presses the keys; here the wiring.
check "LOGIN-TAB: Return hides a password shown with Tab (before anything else)" bash -c 'sed -n "/onAccepted: {/,/^        }/p" "$1" | grep -v "^ *//" | sed -n 2p | grep -qxF "            field.revealed = false;"' _ "$HL"
check "LOGIN-TAB: a wrong password hides it" bash -c 'grep -qxF "    onWrongChanged: if (wrong) revealed = false" "$1" && grep -A3 "function onRejected() {" "$2" | grep -qF "field.wrong = true;"' _ "$HL" "$GQ"
check "LOGIN-TAB: another person chosen hides it" bash -c 'grep -qxF "    onPersonChanged: revealed = false" "$1" && grep -qxF "                    person: root.user ? root.user.name : \"\"" "$2"' _ "$HL" "$GQ"
check "LOGIN-TAB: the field's keys are pressed in CI (greeter_keys_test.sh)" grep -qF 'bash tests/greeter_keys_test.sh' "$ROOT/.github/workflows/ci.yml"
check "UI-9: a password shown with Tab is hidden after 15 s without a key, each key counting again" bash -c 'grep -qxF "    property int revealIdle: 15000" "$1" && grep -A3 "id: revealWatch" "$1" | grep -qF "onTriggered: field.revealed = false" && grep -A3 "Keys.onPressed: event => {" "$1" | grep -qF "revealWatch.restart();" && sed -n "/onRevealedChanged: {/,/^    }/p" "$1" | grep -qF "revealWatch.restart();"' _ "$HL"
# Audit UI-8: what the login screen shows that it did not write (PAM's
# words, a full name from /etc/passwd, a layout's name) is plain text, never
# markup; tests/greeter_keys_test.sh draws "<b>", "<img>" and "<table>".
check "UI-8: every Text on the login screen is plain text" bash -c 'for f in "$1"/*.qml; do t=$(grep -cE "^ *Text \{" "$f"); p=$(grep -cxE " *textFormat: Text\.PlainText" "$f"); [ "$t" -eq "$p" ] || { echo "$f: $t Text, $p plain" >&2; exit 1; }; done; [ "$(cat "$1"/*.qml | grep -cE "^ *Text \{")" -ge 2 ]' _ "$ROOT/shell/greeter"
# Audit UI-5: or, while a username is asked for, the login screen's own
# words (People.nameWords); the full name is read in People.js.
check "UI-8: the words under the line are PAM's or the chosen person's full name" bash -c 'grep -qxF "                    words: root.chosen !== \"\" ? root.chosen" "$1" && grep -qxF "                        : root.message !== \"\" ? Z.failureWords(root.message)" "$1" && grep -qxF "                        : root.askingName ? People.nameWords(root.users.length) : \"\"" "$1" && grep -qF "display: gecos || f[0]" "$2"' _ "$GQ" "$ROOT/shell/greeter/People.js"
check "reduced motion stills the bird" grep -qF 'readonly property bool still: motion === 0' "$ROOT/shell/greeter/Simurgh.qml"
# ADR 0081: the feathers are a wing of Z.wing, lit in a pattern that turns
# at every key; tests/feather_wing_test.sh draws it, here the wiring.
check "0081: no feather a character any more (the wing is drawn whole)" bash -c '! grep -qE "featherCount|plumes|var feathers" "$1" "$2" && grep -qF "model: field.places" "$1" && grep -qF "readonly property var places: Z.wingPlaces(layout)" "$1"' _ "$HL" "$ROOT/shell/greeter/Zafaran.js"
check "0081: lit by the attempt and the key, never by the count" bash -c 'grep -qxF "    readonly property var lit: count > 0 ? Z.wingLight(seed, step) : Z.wingDark()" "$1" && grep -qF "opacity: field.lit[index] ? 1 : Z.wingRest" "$1"' _ "$HL"
check "0081: every key turns the pattern and sends one glint" bash -c 'grep -A3 "if (length !== was) {" "$1" | grep -qF "field.step += 1;" && grep -A3 "if (length !== was) {" "$1" | grep -qF "glint.send();"' _ "$HL"
check "0081: each attempt starts its pattern somewhere new" bash -c 'sed -n "/onAccepted: {/,/^        }/p" "$1" | grep -qF "field.seed = Math.floor(Math.random() * Z.wing);"' _ "$HL"
check "0081: a wrong password sheds the lit feathers in ember" bash -c 'grep -qF "source: \"art/feather-ember.png\"" "$1" && grep -qF "visible: field.shed[index] === true" "$1" && grep -qF "field.shed = field.lit;" "$1"' _ "$HL"
check "0081: the wing's art is drawn and pinned (feather-ember.png, glint.png)" bash -c 'for f in feather-ember glint; do grep -qF "  shell/greeter/art/$f.png" "$1/packaging/art/boot-art.sha256" && grep -qF "\"$f.png\":" "$1/packaging/art/make-boot-art.py" || exit 1; done' _ "$ROOT"
check "0081: Tab: in over Z.revealMs, out at once" bash -c 'grep -qF "duration: Z.revealMs" "$1" && sed -n "/onRevealedChanged: {/,/^    }/p" "$1" | grep -qF "if (revealed && !still)"' _ "$HL"
check "0081: the hint: Caps Lock and another layout, from the keys and from Hyprland after the first frame" bash -c 'grep -qF "readonly property string says: Z.hint(field.capsLock, field.keymap)" "$1" && grep -qF "Z.capsFrom(event.text" "$1" && grep -A8 "function sayDrawn() {" "$2" | grep -qF "askKeyboard();" && grep -qF "command: [\"hyprctl\", \"devices\", \"-j\"]" "$2" && grep -qF "if (event.name === \"activelayout\")" "$2" && grep -qxF "                    keymap: root.keymap" "$2"' _ "$HL" "$GQ"
check "0081: the wing is drawn in CI at three sizes (feather_wing_test.sh)" grep -qF 'bash tests/feather_wing_test.sh' "$ROOT/.github/workflows/ci.yml"
# ADR 0082: the light of the hour. A change of the bird's light only, by
# the local clock, after the first frame; tests/login_light_test.sh draws
# it, here the wiring.
for hour in dawn dusk night; do
    hb=$(sed -n "s/^    $hour: { bird: \"#\([0-9A-F]\{6\}\)\", halo: \"#\([0-9A-F]\{6\}\)\", glow: [0-9.]* },\{0,1\}$/\1 \2/p" "$Z")
    py=$(python3 -c 'import re,sys;s=open(sys.argv[1]).read();m=re.search(r"\"%s\": \(\((0x..), (0x..), (0x..)\), \((0x..), (0x..), (0x..)\)\)" % sys.argv[2], s);print("".join(v[2:] for v in m.groups()[:3])+" "+"".join(v[2:] for v in m.groups()[3:]) if m else "")' "$ART" "$hour")
    check "0082: the $hour light is the same in Zafaran.js and make-boot-art.py ($hb)" test -n "$hb" -a "$hb" = "$py"
    check "0082: its bird and halo are drawn and pinned (art/simurgh-$hour.svg, art/halo-$hour.png)" bash -c 'for f in shell/greeter/art/simurgh-$2.svg shell/greeter/art/halo-$2.png; do [ -s "$1/$f" ] && grep -qF "  $f" "$1/packaging/art/boot-art.sha256" || exit 1; done' _ "$ROOT" "$hour"
done
check "0082: the login screen has no light until its first frame (that frame is the boot screen's)" bash -c 'grep -qxF "    property var light: null" "$1" && [ "$(grep -c "readHour();" "$1")" -eq 1 ] && grep -A6 "function sayDrawn() {" "$1" | grep -qF "readHour();" && grep -qxF "                    light: root.light" "$1"' _ "$GQ"
check "0082: the hour from the local clock alone" grep -qF 'light = Z.hourLight(Z.minuteOf(new Date()));' "$GQ"
check "0082: read each minute while it waits, never with motion reduced (fixed)" grep -qF 'running: root.said && root.motion > 0 && root.phase === "idle"' "$GQ"
check "0082: held lets the hour go: gilt and the same cover picture at every hour" grep -qF 'readonly property var lightNow: held || light === null ? Z.bootLight() : light' "$SQ"
check "0082: the cover's bird has no light" bash -c '! grep -qE "light:|hourLight" "$1" "$2" "$3"' _ "$ROOT/shell/greeter/CoverScene.qml" "$ROOT/shell/greeter/CoverFace.qml" "$ROOT/shell/greeter/HandoffCover.qml"
check "0082: an hour's images load only while it has a weight, off the first frame's way" bash -c '[ "$(grep -c "source: bird.hourWeights\[index\] > 0 ?" "$1")" -eq 2 ] && [ "$(grep -c "asynchronous: true" "$1")" -ge 3 ]' _ "$SQ"
check "0082: nothing but light: still with motion reduced" bash -c '[ "$(grep -c "Behavior on w[A-Z][a-z]* { enabled: !bird.still;" "$1")" -eq 4 ] && grep -qF "Behavior on glow { enabled: !bird.still;" "$1"' _ "$SQ"
check "0082: the light is drawn in CI at three sizes (login_light_test.sh)" grep -qF 'bash tests/login_light_test.sh' "$ROOT/.github/workflows/ci.yml"
# ADR 0079: the login screen makes the desktop's cover's first frame while
# the password is typed; tests/cover_test.sh draws both and compares them.
CG=$ROOT/shell/greeter/CoverGrab.qml
DROP=$ROOT/system/usr/lib/systemd/system/greetd.service.d/simurvan.conf
check "0079: the login screen makes the cover's pictures once its first frame is on the screen, on the first screen" bash -c 'grep -qF "active: win.primary && root.said && !root.coverDone" "$1" && grep -qF "sourceComponent: CoverGrab {" "$1"' _ "$GQ"
check "0079: ... for this screen's size and ratio" bash -c 'grep -A6 "sourceComponent: CoverGrab {" "$1" | grep -qF "screenWidth: win.modelData.width" && grep -A6 "sourceComponent: CoverGrab {" "$1" | grep -qF "ratio: Screen.devicePixelRatio"' _ "$GQ"
check "0079: ... renamed into place, the cover first and the strip last" grep -qF '"mv -f -- \"$1\" \"$2\" && mv -f -- \"$3\" \"$4\"", "sh", parts[0], finals[0], parts[1], finals[1]' "$GQ"
check "0079: ... from items never drawn (opacity 0), nothing of the field in them" bash -c '[ "$(grep -c "^        opacity: 0$" "$1")" -eq 2 ] && ! grep -qE "^ *(Hairline|TextInput|TextEdit|Text|Repeater) *\{|feather\.png|\.text\b" "$1" && ! grep -qE "^ *(Hairline|TextInput|TextEdit|Text|Repeater) *\{|feather\.png|\.text\b" "$2"' _ "$CG" "$ROOT/shell/greeter/CoverScene.qml"
check "0079: ... in PPM (no alpha, nothing to inflate), whole when the strip is there" bash -c 'grep -qF "partPicture: dir + \"/part-cover-\" + key + \".ppm\"" "$1" && grep -qF "strip: dir + \"/strip-\" + key + \".ppm\"" "$1"' _ "$ROOT/shell/greeter/Handoff.js"
check "0079: ... only once it is the screen's size" grep -qF 'Math.round(width) !== Math.round(screenWidth) || Math.round(height) !== Math.round(screenHeight))' "$CG"
check "0079: greetd makes their directory for the greeter, emptied at every start" bash -c 'grep -qx "ExecStartPre=-/usr/bin/rm -rf /run/simurvan/cover" "$1" && grep -qx "ExecStartPre=-/usr/bin/install -d -o greeter -g greeter -m 0755 /run/simurvan/cover" "$1" && [ "$(grep -n "rm -rf /run/simurvan/cover" "$1" | cut -d: -f1)" -lt "$(grep -n "0755 /run/simurvan/cover" "$1" | cut -d: -f1)" ]' _ "$DROP"
check "0079: the login screen and the cover look in the same place" bash -c 'grep -qF "Quickshell.env(\"SIMURVAN_COVER_DIR\") || H.coverDir" "$1" && grep -qF "Quickshell.env(\"SIMURVAN_COVER_DIR\") || H.coverDir" "$2" && grep -qxF "var coverDir = \"/run/simurvan/cover\";" "$3"' _ "$GQ" "$COVER" "$ROOT/shell/greeter/Handoff.js"

# ADR 0074: bin/leave-frame, on fake machines.
LF=$ROOT/system/usr/share/simurvan/bin/leave-frame
lw=$(mktemp -d)
lf() { SIMURVAN_SYS=$lw/sys SIMURVAN_CMDLINE=$lw/cmdline bash "$LF" "$@"; }
lgpu() { rm -rf -- "$lw/sys"; mkdir -p "$lw/sys/class/drm/card0/device" "$lw/sys/bus/pci/drivers/$1"; ln -s "$lw/sys/bus/pci/drivers/$1" "$lw/sys/class/drm/card0/device/driver"; }
echo 'quiet splash' >"$lw/cmdline"
lgpu virtio-pci
check "0074 leave-frame: an ordinary GPU leaves its frame" lf
check "0074 leave-frame: ... and says yes" test "$(lf --why)" = yes
lgpu i915
check "0074 leave-frame: Intel leaves its frame" lf
lgpu nvidia
check "0074 leave-frame: NVIDIA's driver does not" bash -c '! "$@"' _ env SIMURVAN_SYS="$lw/sys" SIMURVAN_CMDLINE="$lw/cmdline" bash "$LF"
check "0074 leave-frame: ... and says why" test "$(lf --why)" = "no: a display is on NVIDIA's driver"
lgpu virtio-pci
echo 'quiet simurvan.handoff=off splash' >"$lw/cmdline"
check "0074 leave-frame: simurvan.handoff=off turns it off" test "$(lf --why)" = "no: simurvan.handoff=off on the kernel command line"
check "0074 leave-frame: an unknown word is a usage error" bash -c '"$@"; [ $? -eq 2 ]' _ env SIMURVAN_SYS="$lw/sys" SIMURVAN_CMDLINE="$lw/cmdline" bash "$LF" --nope
rm -rf -- "$lw"
# ADR 0074: bin/login-prewarm reads the desktop's first files, bounded.
PW=$ROOT/system/usr/share/simurvan/bin/login-prewarm
pw=$(mktemp -d)
mkdir -p "$pw/usr/bin" "$pw/usr/share/simurvan/shell/bar" "$pw/usr/share/simurvan/hypr"
printf 'mako' >"$pw/usr/bin/mako"
head -c 3145728 /dev/zero >"$pw/usr/share/simurvan/shell/bar/Island.qml"
printf 'x' >"$pw/usr/share/simurvan/hypr/look.lua"
list=$(SIMURVAN_ROOT=$pw bash "$PW" --list)
check "0074 prewarm: the desktop's programs and the shell" bash -c 'grep -qx "$2/usr/bin/mako" <<<"$1" && grep -qx "$2/usr/share/simurvan/shell/bar/Island.qml" <<<"$1" && grep -qx "$2/usr/share/simurvan/hypr/look.lua" <<<"$1"' _ "$list" "$pw"
check "0074 prewarm: each file once" test "$(sort <<<"$list" | uniq -d | wc -l)" -eq 0
check "0074 prewarm: reads them and says how much" test "$(SIMURVAN_ROOT=$pw bash "$PW")" = "login prewarm: 3 MiB read into the page cache"
check "0074 prewarm: never past its bound" test "$(SIMURVAN_ROOT=$pw SIMURVAN_PREWARM_MAX_MIB=1 bash "$PW")" = "login prewarm: 0 MiB read into the page cache"
check "0074 prewarm: at idle priority, wanted by greetd" bash -c 'grep -qx "IOSchedulingClass=idle" "$1" && grep -qx "CPUSchedulingPolicy=idle" "$1" && grep -qx "Wants=simurvan-login-prewarm.service" "$2"' _ "$ROOT/system/usr/lib/systemd/system/simurvan-login-prewarm.service" "$ROOT/system/usr/lib/systemd/system/greetd.service.d/simurvan.conf"
rm -rf -- "$pw"
# ADR 0074: the session asks for the cover and for its frame to be left.
check "0074: bin/session asks the shell for its cover" grep -qx 'export SIMURVAN_HANDOFF=1' "$ROOT/system/usr/share/simurvan/bin/session"
check "0074: and its Hyprland to leave its frame, where leave-frame says so" grep -qF 'if "${SIMURVAN_LEAVE_FRAME_CMD:-/usr/share/simurvan/bin/leave-frame}"; then' "$ROOT/system/usr/share/simurvan/bin/session"

# ADR 0076: the login screen starts whole on the frame its Hyprland kept,
# and tells bin/greeter of its first frame.
check "0076: whole from the first frame when the frame was kept, faded in otherwise" bash -c 'grep -qF "readonly property bool adopted: (Quickshell.env(\"SIMURVAN_ADOPT_FRAME\") || \"\") !== \"\"" "$1" && grep -qF "opacity: root.adopted ? 1 : 0" "$1"' _ "$GQ"
check "0076: its first swapped frame on the first screen says it drew, once" bash -c 'grep -A4 "function onFrameSwapped() {" "$1" | grep -qF "if (win.primary)" && grep -A4 "function onFrameSwapped() {" "$1" | grep -qF "root.sayDrawn();" && grep -A5 "function sayDrawn() {" "$1" | grep -qF "if (said)"' _ "$GQ"

# ADR 0076: the boot screen's frame held across Plymouth's exit.
SH=$ROOT/system/usr/share/simurvan/bin/splash-hold
SHU=$ROOT/system/usr/lib/systemd/system/simurvan-splash-hold.service
hw=$(mktemp -d)
mkdir -p "$hw/sys/class/drm/card0/device" "$hw/sys/class/drm/card0-Virtual-1/device" "$hw/sys/class/drm/card1/device" \
    "$hw/sys/class/drm/renderD128/device" "$hw/sys/bus/pci/drivers/bochs-drm" "$hw/sys/bus/pci/drivers/nvidia" "$hw/dev/dri"
ln -s "$hw/sys/bus/pci/drivers/bochs-drm" "$hw/sys/class/drm/card0/device/driver"
ln -s "$hw/sys/bus/pci/drivers/nvidia" "$hw/sys/class/drm/card1/device/driver"
: >"$hw/dev/dri/card0" && : >"$hw/dev/dri/card1" && : >"$hw/dev/dri/renderD128"
# A second GPU Plymouth never drew on (card2, amdgpu, a hybrid laptop's
# other GPU): plymouthd (pid 4242) holds card0, card1 and the render node;
# another process (pid 99) holds card2.
mkdir -p "$hw/sys/class/drm/card2/device" "$hw/sys/bus/pci/drivers/amdgpu" "$hw/proc/4242/fd" "$hw/proc/99/fd"
ln -s "$hw/sys/bus/pci/drivers/amdgpu" "$hw/sys/class/drm/card2/device/driver"
: >"$hw/dev/dri/card2"
echo plymouthd >"$hw/proc/4242/comm" && echo bash >"$hw/proc/99/comm"
ln -s "$hw/dev/dri/card0" "$hw/proc/4242/fd/7" && ln -s "$hw/dev/dri/card1" "$hw/proc/4242/fd/8"
ln -s "$hw/dev/dri/renderD128" "$hw/proc/4242/fd/9" && ln -s "$hw/dev/dri/card2" "$hw/proc/99/fd/3"
hold() { env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$hw/sys" SIMURVAN_DEV="$hw/dev" SIMURVAN_PROC="$hw/proc" "$@"; }
check "0076 hold: each card, never a connector, a render node or NVIDIA's" test "$(hold bash "$SH" --cards)" = "$hw/dev/dri/card0"
# The first to open a card is its master: a card plymouthd does not hold
# would be taken from the compositor that comes for it (a hybrid laptop's
# second GPU), so only Plymouth's own cards are opened, and that holds
# whenever the hold starts (it starts as soon as Plymouth is up).
# Run here, not in a child bash that does not know the function hold (it
# found no command, grep saw nothing, and the check passed whatever the
# hold printed; audit RX-UI-13). Its error is kept: any line in it fails.
held=$(hold bash "$SH" --cards 2>"$hw/cards-err")
check "0076 hold: never a card Plymouth does not hold (it would become its master)" \
    bash -c '[[ -n $1 && ! -s $2 ]] && ! grep -qF -- "$3/dev/dri/card2" <<<"$1"' _ "$held" "$hw/cards-err" "$hw"
# Plymouth leaves simpledrm alone below 1024x768 and draws on /dev/fb0
# instead (QEMU's ramfb: 800x600, #174's GPU job): card0 has no master, and
# opened here it would have become this hold's, and the login screen's
# Hyprland could not take it (it ended with SIGABRT, exit 134).
mkdir -p "$hw/proc/4343/fd" && echo plymouthd >"$hw/proc/4343/comm" && : >"$hw/dev/fb0" && ln -s "$hw/dev/fb0" "$hw/proc/4343/fd/5"
check "0076 hold: Plymouth on the framebuffer device, not on card0: no card held" test -z "$(env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$hw/sys" SIMURVAN_DEV="$hw/dev" SIMURVAN_PROC="$hw/proc-fb" bash -c 'mkdir -p "$SIMURVAN_PROC" && cp -a "$0/proc/4343" "$SIMURVAN_PROC/" && bash "$1" --cards' "$hw" "$SH")"
check "0076 hold: no plymouthd, no card held" test -z "$(env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$hw/sys" SIMURVAN_DEV="$hw/dev" SIMURVAN_PROC="$hw/sys" bash "$SH" --cards)"
env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$hw/sys" SIMURVAN_DEV="$hw/dev" SIMURVAN_PROC="$hw/proc" SIMURVAN_NOTIFY="touch $hw/ready" SIMURVAN_SPLASH_HOLD_LIMIT=20 \
    bash "$SH" 2>"$hw/log" &
hpid=$!
for _ in $(seq 1 100); do [[ -e $hw/ready ]] && break; sleep 0.05; done
check "0076 hold: ready once the cards are open" test -e "$hw/ready"
check "0076 hold: it holds card0 open" bash -c 'ls -l /proc/$1/fd | grep -q "$2/dev/dri/card0$"' _ "$hpid" "$hw"
check "0076 hold: and nothing else of the display" bash -c '! ls -l /proc/$1/fd | grep -q "$2/dev/dri/\(card1\|card2\|renderD128\)$"' _ "$hpid" "$hw"
t0=$(date +%s%N)
kill -TERM "$hpid"
wait "$hpid"
hrc=$?
check "0076 hold: stopped, it lets go at once and cleanly ($(( ($(date +%s%N) - t0) / 1000000 )) ms)" test "$hrc" -eq 0 -a $(( ($(date +%s%N) - t0) / 1000000 )) -lt 1000
check "0076 hold: and says what it held" grep -q 'holding 1 display device(s) for the login screen (at most 20 s)' "$hw/log"
t0=$SECONDS
hold SIMURVAN_NOTIFY=true SIMURVAN_SPLASH_HOLD_LIMIT=1 bash "$SH" 2>"$hw/log"
check "0076 hold: never stopped, it lets go at its limit, cleanly" test $? -eq 0 -a $((SECONDS - t0)) -le 3
check "0076 hold: ... and says so" grep -q 'held for 1 s: letting go' "$hw/log"
rm -f -- "$hw/dev/dri/card0" "$hw/ready"
hold SIMURVAN_NOTIFY="touch $hw/ready" bash "$SH" 2>"$hw/log"
check "0076 hold: nothing to hold: ready, and ends at once" test $? -eq 0 -a -e "$hw/ready"
check "0076 hold: a word it does not know is a usage error" bash -c '"$@"; [ $? -eq 2 ]' _ bash "$SH" --nope
rm -rf -- "$hw"
check "0076 hold: before Plymouth quits, ready only once the cards are open" bash -c 'grep -qx "Before=plymouth-quit.service plymouth-quit-wait.service greetd.service" "$1" && grep -qx "Type=notify" "$1" && grep -qx "NotifyAccess=all" "$1"' _ "$SHU"
# Nothing on the boot's way to the login screen waits for it: it starts
# once Plymouth is up, so it is ready long before plymouth-quit is due
# (after systemd-user-sessions it was the last gate before plymouth-quit,
# 0.19 s every boot of #174's Install job, run 48369392699).
check "0076 hold: starts once Plymouth is up, not after systemd-user-sessions" bash -c 'grep -qx "After=plymouth-start.service" "$1" && ! grep -q "^After=.*systemd-user-sessions" "$1"' _ "$SHU"
check "0076 hold: only while Plymouth runs, and where the frame is handed on" bash -c 'grep -qx "ExecCondition=/usr/bin/plymouth --ping" "$1" && grep -qx "ExecCondition=/usr/share/simurvan/bin/leave-frame" "$1"' _ "$SHU"
check "0076 hold: it goes with greetd, and greetd wants it" bash -c 'grep -qx "PartOf=greetd.service" "$1" && grep -qx "Wants=simurvan-splash-hold.service" "$2"' _ "$SHU" "$ROOT/system/usr/lib/systemd/system/greetd.service.d/simurvan.conf"
check "0076 hold: the login watch lets it go once a login is recorded" bash -c 'sed -n "/^recorded() {/,/^}/p" "$1" | grep -qx "    release_splash_hold" && grep -qF "stop --no-block simurvan-splash-hold.service" "$1"' _ "$ROOT/system/usr/share/simurvan/bin/login-fallback"
check "0076 hold: no fixed wait but its limit, ended by a signal" bash -c 'grep -qx "trap '"'"'exit 0'"'"' TERM INT" "$1" && grep -qx "wait \$!" "$1" && test "$(grep -c "sleep" "$1")" -eq 1' _ "$SH"

# ADR 0181: the login screen's last frame held for the desktop.
LH=$ROOT/system/usr/share/simurvan/bin/login-hold
LHU=$ROOT/system/usr/lib/systemd/system/simurvan-login-hold@.service
lw=$(mktemp -d)
me=$(id -un)
myuid=$(id -u)
mkdir -p "$lw/sys/class/drm/card0/device" "$lw/sys/class/drm/card0-Virtual-1/device" "$lw/sys/class/drm/card1/device" \
    "$lw/sys/class/drm/card2/device" "$lw/sys/class/drm/renderD128/device" "$lw/sys/bus/pci/drivers/bochs-drm" \
    "$lw/sys/bus/pci/drivers/nvidia" "$lw/sys/bus/pci/drivers/amdgpu" "$lw/dev/dri" \
    "$lw/sys/class/vtconsole/vtcon0" "$lw/sys/class/vtconsole/vtcon1"
ln -s "$lw/sys/bus/pci/drivers/bochs-drm" "$lw/sys/class/drm/card0/device/driver"
ln -s "$lw/sys/bus/pci/drivers/nvidia" "$lw/sys/class/drm/card1/device/driver"
ln -s "$lw/sys/bus/pci/drivers/amdgpu" "$lw/sys/class/drm/card2/device/driver"
: >"$lw/dev/dri/card0" && : >"$lw/dev/dri/card1" && : >"$lw/dev/dri/card2" && : >"$lw/dev/dri/renderD128"
echo '(S) dummy device' >"$lw/sys/class/vtconsole/vtcon0/name" && echo 1 >"$lw/sys/class/vtconsole/vtcon0/bind"
echo '(M) frame buffer device' >"$lw/sys/class/vtconsole/vtcon1/name" && echo 1 >"$lw/sys/class/vtconsole/vtcon1/bind"
# The login screen's processes (here: this user, as the user "greeter")
# hold card0, card1 (NVIDIA's) and the render node; a root process
# (logind) and another user's process hold card2.
proc() { # proc PID UID CARD...: a process of user UID holding CARD...
    local p=$lw/proc/$1 n=3 c
    mkdir -p "$p/fd"
    printf 'Name:\tx\nUid:\t%s\t%s\t%s\t%s\n' "$2" "$2" "$2" "$2" >"$p/status"
    shift 2
    for c in "$@"; do ln -sf "$lw/dev/dri/$c" "$p/fd/$n"; n=$((n + 1)); done
}
proc 4242 "$myuid" card0 card1 renderD128
proc 1 0 card0 card2
proc 77 999999 card2
lhold() { env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$lw/sys" SIMURVAN_DEV="$lw/dev" SIMURVAN_PROC="$lw/proc" SIMURVAN_GREETER_USER="$me" "$@"; }
check "0181 hold: the login screen's cards, never a connector, a render node or NVIDIA's" test "$(lhold bash "$LH" --cards)" = "$lw/dev/dri/card0"
# Opened while the login screen's Hyprland is the DRM master, an open
# never becomes one; a card nobody of the login screen holds (a second GPU)
# would make this its master, and the desktop could not take it.
check "0181 hold: never a card the login screen does not hold" bash -c '! grep -qF -- "$1/dev/dri/card2" <<<"$2"' _ "$lw" "$(lhold bash "$LH" --cards)"
check "0181 hold: no login screen user, no card" test -z "$(lhold SIMURVAN_GREETER_USER=no-such-user-0181 bash "$LH" --cards)"
# On the password's path (greetd's account step waits for it): the login
# screen's processes hold a few hundred descriptors, and a fork for each
# made the hold about 1.1 s on the CI VM (ISO E2E run 49665373701). Its
# cards are found with no command run per descriptor: here 400 more of
# them, and readlink (a stand-in that counts) runs once per card at most.
for n in $(seq 10 409); do : >"$lw/dev/other-$n"; ln -sf "$lw/dev/other-$n" "$lw/proc/4242/fd/$n"; done
mkdir -p "$lw/bin" && : >"$lw/readlinks"
printf '#!/bin/sh\necho x >>"%s"\nexec /usr/bin/readlink "$@"\n' "$lw/readlinks" >"$lw/bin/readlink" && chmod +x "$lw/bin/readlink"
check "0181 hold: still the login screen's card among 400 other descriptors" \
    test "$(env -i PATH="$lw/bin:/usr/bin:/bin" SIMURVAN_SYS="$lw/sys" SIMURVAN_DEV="$lw/dev" SIMURVAN_PROC="$lw/proc" SIMURVAN_GREETER_USER="$me" bash "$LH" --cards)" = "$lw/dev/dri/card0"
check "0181 hold: no command run for each descriptor ($(wc -l <"$lw/readlinks") readlink for 3 cards and 403 descriptors)" test "$(wc -l <"$lw/readlinks")" -le 3
for n in $(seq 10 409); do rm -f -- "$lw/dev/other-$n" "$lw/proc/4242/fd/$n"; done
env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$lw/sys" SIMURVAN_DEV="$lw/dev" SIMURVAN_PROC="$lw/proc" SIMURVAN_GREETER_USER="$me" \
    SIMURVAN_NOTIFY="touch $lw/ready" SIMURVAN_LOGIN_HOLD_LIMIT=20 bash "$LH" 4321 2>"$lw/log" &
lpid=$!
for _ in $(seq 1 100); do [[ -e $lw/ready ]] && break; sleep 0.05; done
check "0181 hold: ready once it holds" test -e "$lw/ready"
check "0181 hold: it holds card0 open" bash -c 'ls -l /proc/$1/fd | grep -q "$2/dev/dri/card0$"' _ "$lpid" "$lw"
check "0181 hold: and nothing else of the display" bash -c '! ls -l /proc/$1/fd | grep -q "$2/dev/dri/\(card1\|card2\|renderD128\)$"' _ "$lpid" "$lw"
check "0181 hold: the framebuffer console unbound, the dummy one untouched" \
    bash -c '[[ $(cat "$1/vtcon1/bind") == 0 && $(cat "$1/vtcon0/bind") == 1 ]]' _ "$lw/sys/class/vtconsole"
check "0181 hold: and it says so" grep -q 'holding 1 display device(s) for the desktop, the console unbound (at most 20 s)' "$lw/log"
sleep 0.2
check "0181 hold: the login screen's own processes are not the desktop" kill -0 "$lpid"
check "0181 hold: nor are root's or another person's" kill -0 "$lpid"
t0=$(date +%s%N)
proc 5555 4321 card0
wait "$lpid"
lrc=$?
check "0181 hold: the person's compositor holds the card: it lets go at once, cleanly ($(( ($(date +%s%N) - t0) / 1000000 )) ms)" \
    test "$lrc" -eq 0 -a $(( ($(date +%s%N) - t0) / 1000000 )) -lt 1000
check "0181 hold: the console bound again" test "$(cat "$lw/sys/class/vtconsole/vtcon1/bind")" = 1
check "0181 hold: and says why" grep -q 'the desktop holds the display: letting go' "$lw/log"
rm -rf -- "$lw/proc/5555" "$lw/ready"
t0=$SECONDS
lhold SIMURVAN_NOTIFY=true SIMURVAN_LOGIN_HOLD_LIMIT=1 bash "$LH" 4321 2>"$lw/log"
check "0181 hold: no desktop comes: it lets go at its limit, cleanly" test $? -eq 0 -a $((SECONDS - t0)) -le 3
check "0181 hold: ... the console bound again, and says so" \
    bash -c '[[ $(cat "$1") == 1 ]] && grep -q "held for 1 s and no desktop came: letting go, the console bound again" "$2"' _ "$lw/sys/class/vtconsole/vtcon1/bind" "$lw/log"
env -i PATH=/usr/bin:/bin SIMURVAN_SYS="$lw/sys" SIMURVAN_DEV="$lw/dev" SIMURVAN_PROC="$lw/proc" SIMURVAN_GREETER_USER="$me" \
    SIMURVAN_NOTIFY="touch $lw/ready" SIMURVAN_LOGIN_HOLD_LIMIT=20 bash "$LH" 4321 2>"$lw/log" &
lpid=$!
for _ in $(seq 1 100); do [[ -e $lw/ready ]] && break; sleep 0.05; done
kill -TERM "$lpid"
wait "$lpid"
check "0181 hold: stopped, it lets go and binds the console again" \
    bash -c '[[ $2 == 0 && $(cat "$1") == 1 ]]' _ "$lw/sys/class/vtconsole/vtcon1/bind" "$?"
# Nothing of the login screen to hold (a text login through greetd, NVIDIA
# only): ready at once, the console left bound.
rm -f -- "$lw/ready"
lhold SIMURVAN_NOTIFY="touch $lw/ready" SIMURVAN_GREETER_USER=no-such-user-0181 bash "$LH" 4321 2>"$lw/log"
check "0181 hold: nothing to hold: ready, the console left bound, ends at once" \
    bash -c '[[ $2 == 0 && -e $3 && $(cat "$1") == 1 ]]' _ "$lw/sys/class/vtconsole/vtcon1/bind" "$?" "$lw/ready"
echo 0 >"$lw/sys/class/vtconsole/vtcon1/bind"
lhold bash "$LH" --rebind
check "0181 hold: --rebind binds the framebuffer console, only it" \
    bash -c '[[ $(cat "$1/vtcon1/bind") == 1 && $(cat "$1/vtcon0/bind") == 1 ]]' _ "$lw/sys/class/vtconsole"
check "0181 hold: a word it does not know is a usage error" bash -c '"$@"; [ $? -eq 2 ]' _ bash "$LH" --nope
check "0181 hold: a uid that is not a number is a usage error" bash -c '"$@"; [ $? -eq 2 ]' _ bash "$LH" 12x
# greetd's PAM account step: only for a person (never the login screen's
# own session), only where frames are handed on, always 0.
printf '#!/bin/sh\necho "$*" >>"%s"\n' "$lw/armed" >"$lw/systemctl" && chmod +x "$lw/systemctl"
arm() { rm -f -- "$lw/armed"; env -i PATH=/usr/bin:/bin SIMURVAN_SYSTEMCTL="$lw/systemctl" SIMURVAN_GREETER_USER=greeter "$@" bash "$LH" arm; }
arm PAM_TYPE=account PAM_USER="$me" SIMURVAN_LEAVE_FRAME_CMD=true
check "0181 arm: the person's login starts the hold for their uid" test "$(cat "$lw/armed" 2>/dev/null)" = "start simurvan-login-hold@$myuid.service"
arm PAM_TYPE=account PAM_USER=greeter SIMURVAN_LEAVE_FRAME_CMD=true
check "0181 arm: never for the login screen's own session" test ! -e "$lw/armed"
arm PAM_TYPE=auth PAM_USER="$me" SIMURVAN_LEAVE_FRAME_CMD=true
check "0181 arm: only in the account step" test ! -e "$lw/armed"
arm PAM_TYPE=account PAM_USER="$me" SIMURVAN_LEAVE_FRAME_CMD=false
check "0181 arm: not where no frame is handed on (NVIDIA, simurvan.handoff=off)" test ! -e "$lw/armed"
arm PAM_TYPE=account PAM_USER=no-such-user-0181 SIMURVAN_LEAVE_FRAME_CMD=true
check "0181 arm: not for a user that does not exist" test ! -e "$lw/armed"
check "0181 arm: never refuses a login" bash -c 'env -i PATH=/usr/bin:/bin SIMURVAN_SYSTEMCTL=false PAM_TYPE=account PAM_USER="$2" SIMURVAN_LEAVE_FRAME_CMD=true bash "$1" arm' _ "$LH" "$me"
check "0181 arm: bounded" grep -qF 'timeout 3 "${SIMURVAN_SYSTEMCTL:-systemctl}" start "simurvan-login-hold@$uid.service"' "$LH"
check "0181 hold: no fork in its watch but its sleep (the stat of a descriptor, not readlink)" \
    bash -c 'sed -n "/^taken() {/,/^}/p" "$1" | grep -qF "[[ \$fd -ef \$c ]]" && ! sed -n "/^taken() {/,/^}/p;/^uid_of() {/,/^}/p" "$1" | grep -qE "readlink|\\\$\("' _ "$LH"
rm -rf -- "$lw"
check "0181 hold unit: ready only once it holds, the console bound again however it ends" \
    bash -c 'grep -qx "Type=notify" "$1" && grep -qx "NotifyAccess=all" "$1" && grep -qx "ExecStart=/usr/share/simurvan/bin/login-hold %i" "$1" && grep -qx "ExecStopPost=/usr/share/simurvan/bin/login-hold --rebind" "$1"' _ "$LHU"
check "0181 hold unit: only where frames are handed on, and it goes with greetd" \
    bash -c 'grep -qx "ExecCondition=/usr/share/simurvan/bin/leave-frame" "$1" && grep -qx "PartOf=greetd.service" "$1" && grep -qx "TimeoutStartSec=3" "$1"' _ "$LHU"
PAMF=$ROOT/system/etc/pam.d/simurvan-login
check "0181 PAM: greetd's own stack, its account step as a substack" \
    bash -c 'grep -qE "^auth +include +greetd$" "$1" && grep -qE "^account +substack +greetd$" "$1" && grep -qE "^password +include +greetd$" "$1" && grep -qE "^session +include +greetd$" "$1"' _ "$PAMF"
# PAM reads `substack` and `include` only as the whole control: in brackets
# it took `substack` for a module, failed to load it and refused every
# login (ISO E2E run 49660697816, dual-boot job: "PAM unable to
# dlopen(/usr/lib/security/substack)"). Every line: TYPE, then one control
# word or one bracketed set of actions, then a module path (.so) or, for
# include and substack, a service.
check "0181 PAM: every line is TYPE CONTROL MODULE, include and substack bare" bash -c '
    while read -r type control rest; do
        [[ -z $type || $type == "#"* ]] && continue
        [[ $type =~ ^(auth|account|password|session)$ ]] || exit 1
        case $control in
            include | substack) [[ $rest =~ ^[a-z][a-z0-9-]*$ ]] || exit 1 ;;
            required | requisite | sufficient | optional) [[ $rest =~ ^pam_[a-z_]+\.so( |$) ]] || exit 1 ;;
            \[*\]) [[ $rest =~ ^pam_[a-z_]+\.so( |$) ]] || exit 1 ;;
            *) exit 1 ;;
        esac
    done <"$1"' _ "$PAMF"
check "0181 PAM: then the hold, optional, after greetd's account step" \
    bash -c 'grep -nE "^account" "$1" | tail -n1 | grep -qE "account +optional +pam_exec.so quiet /usr/share/simurvan/bin/login-hold arm$"' _ "$PAMF"
GT=$ROOT/system/usr/share/simurvan/config/greetd.toml
check "0181 greetd: the person's login through simurvan-login, the login screen's through greetd" \
    bash -c 'sed -n "/^\[general\]/,/^\[/p" "$1" | grep -qx "service = \"simurvan-login\"" && sed -n "/^\[default_session\]/,/^\[/p" "$1" | grep -qx "service = \"greetd\""' _ "$GT"
check "0181 text login: the console bound again first" \
    bash -c 'grep -m1 "^ExecStartPre=" "$1" | grep -qx "ExecStartPre=-/usr/share/simurvan/bin/login-hold --rebind"' _ "$ROOT/system/usr/lib/systemd/system/simurvan-text-login.service"

# The login path waits for no network (a change learned from the third-party distro, measured on
# Simurvan's E2E journals): systemd-user-sessions, which plymouth-quit and
# greetd follow, keeps systemd's gates except network.target.
US="$ROOT/system/etc/systemd/system/systemd-user-sessions.service"
check "login path: systemd-user-sessions is not after network.target" bash -c '! grep -E "^(After|Wants|Requires)=.*network" "$1"' _ "$US"
check "login path: and keeps remote-fs, nss-user-lookup and home.mount" grep -qx 'After=remote-fs.target nss-user-lookup.target home.mount' "$US"
check "login path: and runs systemd's own program" bash -c 'grep -qx "ExecStart=/usr/lib/systemd/systemd-user-sessions start" "$1" && grep -qx "ExecStop=/usr/lib/systemd/systemd-user-sessions stop" "$1"' _ "$US"
# What the missing network.target costs is written down (audit RX-UI-15).
A0170="$ROOT/docs/adr/0170-the-login-path-waits-for-no-network-and-what-that-costs.md"
check "login path: the unit names the ADR that says what it costs" grep -qx '# What this costs at shutdown, and why it is taken: ADR 0170.' "$US"
check "login path: ADR 0170 names the shutdown cost, and the index lists it" bash -c 'grep -q "^## Accepted residual risk" "$1" && grep -q "ssh" "$1" && grep -qF "$(basename "$1")" "$2"' _ "$A0170" "$ROOT/docs/adr/README.md"
# The greeter is trusted with the next login (audit RX-UI-9).
A0171="$ROOT/docs/adr/0171-greetd-trusts-its-greeter-with-the-next-login.md"
check "greeter: the launch names the ADR that says the greeter is trusted" bash -c 'grep -B6 "Greetd.launch" "$1" | grep -qF "trusted" && grep -B6 "Greetd.launch" "$1" | grep -qF "(ADR 0171)"' _ "$ROOT/shell/greeter/Greeter.qml"
check "greeter: ADR 0171 says what a taken greeter can do, and the index lists it" bash -c 'grep -q "passwords typed" "$1" && grep -q "LD_PRELOAD" "$1" && grep -qF "$(basename "$1")" "$2"' _ "$A0171" "$ROOT/docs/adr/README.md"
LD="$ROOT/system/usr/lib/systemd/system/ldconfig.service.d/simurvan.conf"
check "boot: no second ldconfig after an update, an empty cache still rebuilt" bash -c 'grep -qx "ConditionNeedsUpdate=" "$1" && grep -qx "ConditionFileNotEmpty=|!/etc/ld.so.cache" "$1"' _ "$LD"
check "boot: the first boot's disable reloads no unit" grep -qx 'systemctl disable --no-reload simurvan-firstboot.service' "$ROOT/system/usr/share/simurvan/bin/firstboot"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
