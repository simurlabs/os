#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ and backticks, as the files hold them
# Client-only software rendering and the shell's watchdog (ADR 0036), with
# stand-ins for Hyprland, hyprctl, systemd, D-Bus and notifications:
#   bin/client-env   the machine's client environment, forced software,
#                    handed to systemd and D-Bus activation, the GPU line
#   bin/session      Hyprland never gets it, its clients and D-Bus do
#   bin/shell-watch  a shell that shows nothing is restarted once in
#                    software, with a journal line and a notification
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/system/usr/share/simurvan/bin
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
# The programs from the checkout (installed 755; 644 here).
for p in client-env session shell-watch; do
    printf '#!/bin/sh\nexec bash %q "$@"\n' "$B/$p" >"$bin/$p"
done
cat >"$bin/systemctl" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/systemctl"
for n in "${@:3}"; do echo "$n=${!n}" >>"$WORK/systemctl-env"; done
S
cat >"$bin/dbus-update-activation-environment" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/dbus"
S
cat >"$bin/printenv-all" <<'S'
#!/usr/bin/env bash
env | sort >"$WORK/child-env"
S
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
env | sort >"$WORK/hyprland-env"
[[ -e $HOME/.config/hypr/hyprland.lua ]] && echo yes >"$WORK/entry-at-hyprland"
cp -- "$WORK/simurvan" "$WORK/simurvan-at-hyprland" 2>/dev/null
S
# systemd-cat: runs the command after --; without one, keeps what it reads.
cat >"$bin/systemd-cat" <<'S'
#!/usr/bin/env bash
tag=
while (($#)); do
    case $1 in
        -t) tag=$2; shift 2 ;;
        -p) shift 2 ;;
        --) shift; echo "$tag" >>"$WORK/journal-tags"; exec "$@" ;;
        *) shift ;;
    esac
done
while IFS= read -r l; do echo "$tag: $l" >>"$WORK/journal"; done
S
# The shell's Hyprland: its layers are in $WORK/layers.
cat >"$bin/hyprctl" <<'S'
#!/usr/bin/env bash
[[ $* == "-j layers" ]] || exit 1
cat "$WORK/layers" 2>/dev/null || echo '{}'
S
cat >"$bin/pkill" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/pkill"
S
printf '#!/bin/sh\nexit 1\n' >"$bin/pgrep"
# setsid -f CMD: the restarted shell; it draws when $DRAWS_IN_SOFTWARE and
# it got the software set from client-env.
cat >"$bin/setsid" <<'S'
#!/usr/bin/env bash
shift
echo "$*" >"$WORK/restarted"
"$@"
S
cat >"$bin/qs" <<'S'
#!/usr/bin/env bash
env | sort >"$WORK/qs-env"
if [[ -n ${DRAWS_IN_SOFTWARE:-} && ${LIBGL_ALWAYS_SOFTWARE:-} == 1 ]]; then
    echo '{"Virtual-1":{"levels":{"2":[{"namespace": "simurvan-rail"},{"namespace": "simurvan-island"}]}}}' >"$WORK/layers"
fi
S
# simurvan theme apply (ADR 0080): slow enough that a session that did not
# wait for it would start Hyprland first (Hyprland keeps what it had said).
cat >"$bin/simurvan" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/simurvan"
sleep 0.3
echo 'wrote a theme file'
echo done >>"$WORK/simurvan"
[[ -z ${THEME_APPLY_FAILS:-} ]] || { echo 'error: no theme' >&2; exit 1; }
S
# setup-user (ADR 0093): places the person's entry file, says so.
cat >"$bin/setup-user" <<'S'
#!/usr/bin/env bash
echo setup-user >>"$WORK/simurvan"
[[ -z ${SETUP_FAILS:-} ]] || { echo 'error: cannot set up' >&2; exit 1; }
mkdir -p "$HOME/.config/hypr" && : >"$HOME/.config/hypr/hyprland.lua"
echo 'placed hypr/hyprland.lua'
S
cat >"$bin/notify-send" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$WORK/notified"
S
chmod +x "$bin"/*

fresh() {
    rm -f -- "$work"/{systemctl,systemctl-env,dbus,child-env,hyprland-env,journal,journal-tags,layers,pkill,restarted,qs-env,notified,simurvan,simurvan-at-hyprland,entry-at-hyprland}
}
E() { # E [VAR=value...] CMD...: with the stand-ins and nothing else
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" HOME="$work/home" SIMURVAN_SYS="$work/sys" \
        SIMURVAN_CLIENT_ENV="$work/client.env" SIMURVAN_GREETER_LIB="$work/lib" \
        SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" SIMURVAN_SETUP_USER_CMD="$bin/setup-user" "$@"
}
gpu() { # gpu DRIVER VENDOR DEVICE
    rm -rf -- "$work/sys"
    mkdir -p "$work/sys/class/drm/card0/device" "$work/sys/class/drm/card0-Virtual-1" "$work/sys/bus/pci/drivers/$1"
    ln -s "$work/sys/bus/pci/drivers/$1" "$work/sys/class/drm/card0/device/driver"
    echo "$2" >"$work/sys/class/drm/card0/device/vendor"
    echo "$3" >"$work/sys/class/drm/card0/device/device"
}
has() { grep -qx -- "$2" "$work/$1"; }
lacks() { ! grep -q -- "^$2=" "$work/$1"; }
vmware_env() {
    printf '%s\n' '# Written by `simurvan machine detect` at install and at every boot (ADR 0036).' \
        '# VMware' LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo >"$work/client.env"
}

# ---- client-env
gpu virtio-pci 0x1af4 0x1050
fresh
check "no client.env: nothing to print" test -z "$(E client-env --print)"
E client-env printenv-all
check "no client.env: the app starts as it is" lacks child-env LIBGL_ALWAYS_SOFTWARE
E client-env --push
check "nothing to hand to systemd or D-Bus" test ! -e "$work/systemctl" -a ! -e "$work/dbus"

vmware_env
check "the machine's set, in order" test "$(E client-env --print | tr '\n' ' ')" = "LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo "
E client-env printenv-all
for v in LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo; do
    check "an app gets $v" has child-env "$v"
done
E client-env --push
check "systemd's user manager imports the set" has systemctl "--user import-environment LIBGL_ALWAYS_SOFTWARE QT_QUICK_BACKEND GSK_RENDERER"
check "with its values" has systemctl-env LIBGL_ALWAYS_SOFTWARE=1
check "D-Bus activation gets it" has dbus "LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo"

printf '# mine\nQT_QUICK_BACKEND=rhi\nnot a line\nMY_VAR=a=b\n' >"$work/client.env"
check "the admin's file, read as written" test "$(E client-env --print | tr '\n' ' ')" = "QT_QUICK_BACKEND=rhi MY_VAR=a=b "
check "forced software wins over it, one line per name" \
    test "$(E SIMURVAN_CLIENT_SOFTWARE=1 client-env --print | tr '\n' ' ')" = "QT_QUICK_BACKEND=software MY_VAR=a=b LIBGL_ALWAYS_SOFTWARE=1 GSK_RENDERER=cairo "
rm -f "$work/client.env"
check "forced software alone" test "$(E SIMURVAN_CLIENT_SOFTWARE=1 client-env --print | tr '\n' ' ')" = "LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo "
check "no command: usage, exit 2" bash -c '"$1" >/dev/null 2>&1; test $? -eq 2' _ "$bin/client-env"

check "the GPU line" test "$(E client-env --gpu)" = "virtio-pci 0x1af4:0x1050"
mkdir -p "$work/sys/class/drm/card1/device"
echo 0x10de >"$work/sys/class/drm/card1/device/vendor"
echo 0x2684 >"$work/sys/class/drm/card1/device/device"
check "two GPUs, one without a driver" test "$(E client-env --gpu)" = "virtio-pci 0x1af4:0x1050, no driver 0x10de:0x2684"
# The firmware's framebuffer (simpledrm, ADR 0050): a platform device
# with no PCI ids, named by its driver alone.
mkdir -p "$work/sys/class/drm/card2/device" "$work/sys/bus/platform/drivers/simple-framebuffer"
ln -s "$work/sys/bus/platform/drivers/simple-framebuffer" "$work/sys/class/drm/card2/device/driver"
check "the firmware's framebuffer, by its driver alone" \
    test "$(E client-env --gpu)" = "virtio-pci 0x1af4:0x1050, no driver 0x10de:0x2684, simple-framebuffer"
rm -rf "$work/sys"
check "no GPU" test "$(E client-env --gpu)" = "none"
# SH-L1: a hybrid laptop. DRM numbers its cards in the order their drivers
# bind, which can change from boot to boot; the line is the key of what
# the greeter and the session remember for this GPU (`software`), so it
# must follow the devices (their PCI addresses), never the card numbers.
pci() { # pci ADDR DRIVER VENDOR DEVICE: a PCI device, as sysfs has it
    local p=$work/sys/devices/pci0000:00/$1
    mkdir -p "$p" "$work/sys/bus/pci/drivers/$2"
    ln -s "$work/sys/bus/pci/drivers/$2" "$p/driver"
    echo "$3" >"$p/vendor"
    echo "$4" >"$p/device"
}
card() { # card CARD ADDR: DRM's card CARD on the PCI device ADDR, as sysfs links it
    local d=$work/sys/devices/pci0000:00/$2/drm/$1
    mkdir -p "$d" "$work/sys/class/drm"
    ln -s ../.. "$d/device"
    ln -s "../../devices/pci0000:00/$2/drm/$1" "$work/sys/class/drm/$1"
}
hybrid() { # hybrid CARD ADDR CARD ADDR: which card each device got at this boot
    rm -rf -- "$work/sys"
    pci 0000:00:02.0 i915 0x8086 0x9a49
    pci 0000:01:00.0 nvidia 0x10de 0x2520
    card "$1" "$2"
    card "$3" "$4"
}
hybrid card0 0000:00:02.0 card1 0000:01:00.0
one=$(E client-env --gpu)
hybrid card0 0000:01:00.0 card1 0000:00:02.0
two=$(E client-env --gpu)
hybrid card2 0000:00:02.0 card10 0000:01:00.0
ten=$(E client-env --gpu)
check "SH-L1: two GPUs: one line, by their PCI addresses ($one)" test "$one" = "i915 0x8086:0x9a49, nvidia 0x10de:0x2520"
check "SH-L1: ... the same when they bind the other way round ($two)" test "$two" = "$one"
check "SH-L1: ... and past card9, whose name sorts before card2 ($ten)" test "$ten" = "$one"
rm -rf "$work/sys"

# ---- session
gpu virtio-pci 0x1af4 0x1050
fresh
E bash "$B/session"
check "session: an ordinary GPU, nothing forced" lacks hyprland-env SIMURVAN_CLIENT_SOFTWARE
check "session: through systemd-cat (simurvan-session)" has journal-tags simurvan-session
check "session: nothing to push" test ! -e "$work/dbus"
check "session: the theme applied again (ADR 0080)" has simurvan 'theme apply'
check "session: ... and done before Hyprland starts" has simurvan-at-hyprland 'done'
check "session: ... said in the journal (simurvan-theme)" has journal 'simurvan-theme: wrote a theme file'
fresh
E THEME_APPLY_FAILS=1 SIMURVAN_LEAVE_FRAME_CMD=false bash "$B/session" >"$work/console" 2>&1
check "session: a failed theme apply does not stop the desktop" test -s "$work/hyprland-env"
check "session: ... its error in the journal" has journal 'simurvan-theme: error: no theme'
check "session: ... nothing on the console" test ! -s "$work/console"

# ADR 0093 (audit UI-1): a person the machine has not set up yet (added
# after the install) is set up at their login, before the theme and
# Hyprland, once.
rm -rf -- "${work:?}/home"
fresh
E SIMURVAN_LEAVE_FRAME_CMD=false bash "$B/session" >"$work/console" 2>&1
check "UI-1: a person not set up yet is set up at the login" has simurvan setup-user
check "UI-1: ... before the theme is applied" test "$(head -n1 "$work/simurvan")" = setup-user
check "UI-1: ... and Hyprland starts with their entry file" test -s "$work/entry-at-hyprland"
check "UI-1: ... said in the journal (simurvan-setup-user)" has journal 'simurvan-setup-user: placed hypr/hyprland.lua'
check "UI-1: ... nothing on the console" test ! -s "$work/console"
fresh
E bash "$B/session"
check "UI-1: set up once: the next login leaves them as they are" bash -c '! grep -qx setup-user "$1"' _ "$work/simurvan"
check "UI-1: ... and starts the desktop" test -s "$work/entry-at-hyprland"
rm -rf -- "${work:?}/home"
fresh
E SETUP_FAILS=1 SIMURVAN_LEAVE_FRAME_CMD=false bash "$B/session" >"$work/console" 2>&1
check "UI-1: a failed setup never stops the login" test -s "$work/hyprland-env"
check "UI-1: ... its error in the journal" has journal 'simurvan-setup-user: error: cannot set up'
check "UI-1: ... nothing on the console" test ! -s "$work/console"
rm -rf -- "${work:?}/home"

gpu vmwgfx 0x15ad 0x0405
fresh
E bash "$B/session"
check "session on vmwgfx: its clients in software" has hyprland-env SIMURVAN_CLIENT_SOFTWARE=1
for v in LIBGL_ALWAYS_SOFTWARE QT_QUICK_BACKEND GSK_RENDERER; do
    check "session on vmwgfx: Hyprland itself never gets $v" lacks hyprland-env "$v"
done
check "session on vmwgfx: D-Bus activation draws in software" has dbus "LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo"
check "session on vmwgfx: so does systemd's user manager" has systemctl "--user import-environment LIBGL_ALWAYS_SOFTWARE QT_QUICK_BACKEND GSK_RENDERER"

gpu virtio-pci 0x1af4 0x1050
mkdir -p "$work/lib"
echo 'virtio-pci 0x1af4:0x1050' >"$work/lib/software"
fresh
E bash "$B/session"
check "session: the login screen's memory for this GPU forces software" has hyprland-env SIMURVAN_CLIENT_SOFTWARE=1
echo 'i915 0x8086:0x46a6' >"$work/lib/software"
fresh
E bash "$B/session"
check "session: not another GPU's" lacks hyprland-env SIMURVAN_CLIENT_SOFTWARE
rm -rf -- "${work:?}/lib"
mkdir -p "$work/home/.local/state/simurvan"
printf 'gpu\tvirtio-pci 0x1af4:0x1050\nwhen\tx\nresult\tsoftware\n' >"$work/home/.local/state/simurvan/shell-drew-nothing"
fresh
E bash "$B/session"
check "session: the shell's memory (it drew in software) forces software" has hyprland-env SIMURVAN_CLIENT_SOFTWARE=1
printf 'gpu\tvirtio-pci 0x1af4:0x1050\nwhen\tx\nresult\tnothing\n' >"$work/home/.local/state/simurvan/shell-drew-nothing"
fresh
E bash "$B/session"
check "session: not when software drew nothing either" lacks hyprland-env SIMURVAN_CLIENT_SOFTWARE
rm -rf -- "${work:?}/home"

# ---- shell-watch
state=$work/home/.local/state/simurvan/shell-drew-nothing
W() { E SIMURVAN_SHELL_WAIT=1 SIMURVAN_SHELL_DIR=/usr/share/simurvan/shell "$@" bash "$B/shell-watch" 2>/dev/null; }
fresh
echo '{"Virtual-1":{"levels":{"2":[{"namespace": "simurvan-rail"},{"namespace": "simurvan-island"}]}}}' >"$work/layers"
mkdir -p "$(dirname "$state")" && echo old >"$state"
W
check "shell on the screen: exit 0" test $? -eq 0
check "nothing restarted" test ! -e "$work/restarted" -a ! -e "$work/pkill"
check "the journal says when it showed, and nothing else" grep -qxE 'simurvan-shell-watch: the shell is on the screen \([0-9]+ s after the desktop started\)' "$work/journal"
check "one line" test "$(wc -l <"$work/journal")" -eq 1
check "an old finding is over" test ! -e "$state"

fresh
echo '{"Virtual-1":{"levels":{"2":[{"namespace": "simurvan-rail"}]}}}' >"$work/layers"
W DRAWS_IN_SOFTWARE=1
check "no island: drew nothing, then drew in software (exit 0)" test $? -eq 0
check "the journal names the GPU" has journal 'simurvan-shell-watch: the desktop shell drew nothing (GPU: virtio-pci 0x1af4:0x1050); restarting it with software rendering'
check "the running shell was stopped (that one only)" grep -qx -- "-u $(id -u) -x -f qs -p /usr/share/simurvan/shell" "$work/pkill"
check "started again through client-env, output to the journal" has restarted "systemd-cat -t simurvan-shell -- $bin/client-env qs -p /usr/share/simurvan/shell"
check "in software" has qs-env LIBGL_ALWAYS_SOFTWARE=1
check "handed to D-Bus activation too" has dbus "LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo"
check "a notification names the GPU" grep -qF 'The desktop shell drew nothing (GPU: virtio-pci 0x1af4:0x1050)' "$work/notified"
check "says it drew in software" grep -q 'drew with software rendering (GPU: virtio-pci 0x1af4:0x1050)' "$work/journal"
check "kept for doctor and the next session" grep -qx "result	software" "$state"
check "for this GPU" grep -qx "gpu	virtio-pci 0x1af4:0x1050" "$state"

fresh
W
check "nothing in software either: exit 1" test $? -eq 1
check "says so" grep -q 'drew nothing in software rendering either' "$work/journal"
check "kept as nothing" grep -qx "result	nothing" "$state"

fresh
W SIMURVAN_CLIENT_SOFTWARE=1
check "started in software already and nothing: exit 1" test $? -eq 1
check "not restarted again" test ! -e "$work/restarted" -a ! -e "$work/pkill"
check "says it" grep -q 'drew nothing, in software rendering too' "$work/journal"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
