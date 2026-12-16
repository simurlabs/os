#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2329  # `A && pass || fail` is intended: pass never fails; checks are run through wait_for
# End-to-end test of how the login screen and the desktop draw (ADR 0036),
# started at every boot by gpu-e2e.service; `gpu-guest.sh --prep` runs
# before greetd (gpu-e2e-prep.service) and lays down what the case needs
# there. State lives in /var/log/e2e (@log); the case (vmware, watchdog,
# login-fallback, or one of the GPU matrix: std, virtio-vga,
# virtio-gpu-pci, qxl-vga, bochs-display, ramfb) in /var/log/e2e/mode. Prints "E2E: PASS|FAIL <name>", then
# "E2E-STAGE-DONE <n>" or "E2E-RESULT PASS|FAIL". The runner
# (gpu-x86_64.sh) takes the screens asked for with "E2E-SHOT <name>" and
# judges their pixels; it types the password after "E2E-GREETER-READY" and
# keys after "E2E-KEYS".
#
#   matrix      one boot on that display device: the machine layer names
#               its driver, no quirk; the greeter draws with the GPU path,
#               its watchdog quiet; the password logs in; the shell's
#               layers are up, its watchdog quiet; machine.txt said ahead
#               that the card draws in software (ADR 0050) and Mesa's
#               renderer on the card (RENDERER) is llvmpipe; doctor says
#               drawn in software
#   vmware 1    on QEMU's VMware SVGA: the device is there and Linux's
#               vmwgfx refuses it (QEMU's device has no pitchlock), leaving
#               no DRM device; the machine layer claims no vmwgfx quirk
#               (client.env and env.lua say nothing is needed); the
#               greeter's Hyprland cannot start and the text login takes
#               tty1, with its journal line. No picture at all: the
#               display fallback (ADR 0052) records no-display, puts
#               nomodeset on every boot entry and restarts the machine by
#               itself once this stage lets it (test-only hold-reboot).
#               (Should a QEMU ever give vmwgfx the device, the machine
#               layer is checked for the quirk instead.)
#   vmware 2    the same VMware SVGA with nomodeset: vmwgfx stays off and
#               simpledrm drives the firmware's framebuffer; machine.txt
#               says software; the greeter is on the screen; doctor says
#               the driver is kept off; no new fallback is asked for;
#               `simurvan machine display-retry` takes nomodeset out of the
#               entries and the record away. Then a client.env of the
#               person's own with the software set, for boot 3.
#   vmware 3    on the standard VGA with that client.env: kept as theirs;
#               the greeter's layer is on the screen, its qs in software,
#               its Hyprland not; its output in the journal; the password
#               logs in; the shell is up, in software, Hyprland not;
#               systemd's user manager has the set; Super+E opens Nautilus
#               in software; so does D-Bus activation; doctor says the apps
#               draw in software
#   gles2 1     a GPU with no OpenGL ES 3.0 (test-only gles2-only: Mesa's
#               override for the greeter's Hyprland): Hyprland says it
#               found no GLES 3 context; the greeter's text login says what
#               the next start does; the login is recorded with its cause;
#               the display fallback puts nomodeset on every entry and
#               does not restart (there is a picture)
#   gles2 2     nomodeset: simpledrm, llvmpipe; the greeter draws (the
#               switch is not for the firmware's framebuffer), the password
#               logs in, the desktop draws; doctor says why
#   login-fallback 1
#               greetd cannot start (its binary moved away by --prep):
#               systemd gives up (start-limit-hit) and Simurvan's text
#               login takes tty1 (OnFailure=), with why and how to report
#               it on the screen; doctor says so (ADR 0050)
#   login-fallback 2
#               greetd is back; the greeter hangs (test-only file): the
#               login watch's deadline (30 s for the test) passes, its
#               journal line says so, greetd is stopped and the text login
#               takes tty1
#   watchdog 1  the greeter runs and shows nothing (test-only file): the
#               text login on tty1 and the journal line naming the GPU
#               within 30 s of greetd's start; the retry is remembered for
#               this GPU; doctor says so
#   watchdog 2  the greeter tried again in software, drew, and kept it for
#               this GPU; doctor says so. After the login the shell shows
#               nothing (test-only file): shell-watch says so and restarts
#               it in software with a notification naming the GPU; then
#               says that software drew nothing either; doctor says so
#
# Never run this on a real machine.

set -uo pipefail

STATE=/var/log/e2e
mkdir -p "$STATE"
SOFT=(LIBGL_ALWAYS_SOFTWARE=1 QT_QUICK_BACKEND=software GSK_RENDERER=cairo)

if [[ ${1:-} == --prep ]]; then
    # Before greetd. The case: the credential systemd took from the VM's
    # SMBIOS OEM strings, else those strings as the firmware gave them.
    if [[ ! -s $STATE/mode ]]; then
        c=$(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/simurvan.e2e.case" 2>/dev/null)
        [[ -n $c ]] || c=$(grep -aoE 'simurvan\.e2e\.case=[a-z-]+' /sys/firmware/dmi/tables/DMI 2>/dev/null | head -n1 | cut -d= -f2)
        printf '%s\n' "$c" >"$STATE/mode"
        echo "E2E: case '$c' (credential: $([[ -s ${CREDENTIALS_DIRECTORY:-/nonexistent}/simurvan.e2e.case ]] && echo yes || echo no))"
    fi
    if [[ $(cat "$STATE/mode") == watchdog && ! -e $STATE/stage ]]; then
        mkdir -p /etc/simurvan/e2e
        : >/etc/simurvan/e2e/greeter-draws-nothing
    fi
    # ADR 0052: the display fallback restarts the machine when there is
    # no picture; boot 1 of vmware ends its checks first. gles2: a GPU
    # with no OpenGL ES 3.0, for the greeter's Hyprland.
    if [[ $(cat "$STATE/mode") == vmware && ! -e $STATE/stage ]]; then
        mkdir -p /etc/simurvan/e2e
        : >/etc/simurvan/e2e/hold-reboot
    fi
    if [[ $(cat "$STATE/mode") == gles2 && ! -e $STATE/stage ]]; then
        mkdir -p /etc/simurvan/e2e
        : >/etc/simurvan/e2e/gles2-only
    fi
    # ADR 0050: greetd that cannot start, as a broken update could leave it.
    if [[ $(cat "$STATE/mode") == login-fallback && ! -e $STATE/stage ]]; then
        mv /usr/bin/greetd /usr/bin/greetd.e2e-off
    fi
    sync
    exit 0
fi
FAILS=0
B=http://10.0.2.2:8000
SHELL_DIR=/usr/share/simurvan/shell

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
# Why the login screen's Hyprland ended, when it did not draw: its last
# lines (the start's lines, which fill "greeter drawn", left out), the
# kernel's and systemd-coredump's word on a crash, and Hyprland's own crash
# report (#174's ramfb case: "Hyprland exited with 134" and nothing more
# within the 3000 characters of a FAIL line).
greeter_crash() {
    local r
    say "NOTE greeter's Hyprland, its last lines: $(journalctl -b --no-pager -o cat -t simurvan-greeter-hyprland 2>&1 | grep -avE 'EGL|initManagers|libinput|libseat' | tail -n 30 | tr '\n' '|' | cut -c1-2900)"
    say "NOTE its crash, systemd-coredump: $(coredumpctl info --no-pager 2>&1 | grep -aE 'Signal:|Executable:|Command Line:|#[0-9]+ ' | head -n 40 | tr '\n' '|' | cut -c1-2900)"
    say "NOTE its crash, the kernel: $(journalctl -b -k --no-pager -o cat 2>&1 | grep -aiE 'hyprland|segfault|traps:' | tail -n 8 | tr '\n' '|' | cut -c1-1500)"
    for r in /var/lib/simurvan/greeter/cache/hyprland/hyprlandCrashReport*.txt /run/user/*/simurvan-greeter/home/.cache/hyprland/hyprlandCrashReport*.txt; do
        [[ -f $r ]] && say "NOTE its crash report $r: $(grep -avE '^\s*$' "$r" | head -n 60 | tr '\n' '|' | cut -c1-2900)"
    done
    return 0
}
pass() { say "PASS $1"; }
fail() { say "FAIL $1: $(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-3000)"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
finish() {
    {
        echo "--- journal: greeter, session, watchdogs"
        journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-qs -t simurvan-shell-watch -t simurvan-shell 2>&1 | tail -n 120
        journalctl -b --no-pager -t simurvan-greeter-hyprland 2>&1 | tail -n 60
        journalctl -b --no-pager -t simurvan-session 2>&1 | tail -n 60
    } >>"$STATE/log"
    if [[ -s $STATE/failed ]] || ((FAILS)); then say "E2E-RESULT FAIL"; else say "E2E-RESULT PASS"; fi
    touch "$STATE/finished"
    sync
    systemctl poweroff
    exit 0
}
next() { # next STAGE: the next boot runs STAGE
    echo "$1" >"$STATE/stage"
    sync
    say "E2E-STAGE-DONE $(cat "$STATE/stage.now")"
    systemctl reboot
    exit 0
}
wait_for() { # wait_for SECONDS CMD...: true once CMD is
    local end=$((SECONDS + $1))
    shift
    while ((SECONDS < end)); do
        "$@" && return 0
        sleep 1
    done
    "$@"
}
shot() { # shot NAME: the runner takes the screen; wait until it has
    say "E2E-SHOT $1"
    for _ in $(seq 1 60); do
        curl -fsS -m 2 -o /dev/null "$B/shots/$1" 2>/dev/null && return 0
        sleep 0.5
    done
    fail "screen $1" "the runner did not take it within 30 s"
}

environ() { tr '\0' '\n' <"/proc/$1/environ" 2>/dev/null; }
has_env() { environ "$1" | grep -qx -- "$2"; }
lacks_env() { ! environ "$1" | grep -q -- "^$2="; }
in_software() { # in_software PID: has the whole client software set
    local v
    for v in "${SOFT[@]}"; do has_env "$1" "$v" || return 1; done
}
not_in_software() { # not_in_software PID: none of it
    local v
    for v in "${SOFT[@]}"; do lacks_env "$1" "${v%%=*}" || return 1; done
}

gid=$(id -u greeter)
grun=/run/user/$gid
uid=$(id -u saman)
urun=/run/user/$uid
greeter_hypr() { pgrep -u greeter -x Hyprland | head -n1; }
greeter_qs() { pgrep -u greeter -x -f "qs -p $SHELL_DIR/greeter.qml" | head -n1; }
user_hypr() { pgrep -u saman -x Hyprland | head -n1; }
user_qs() { pgrep -u saman -x -f "qs -p $SHELL_DIR" | head -n1; }
greeter_layers() {
    local sig
    sig=$(cat "$grun/simurvan-greeter/instance" 2>/dev/null) || return 1
    runuser -u greeter -- env XDG_RUNTIME_DIR="$grun" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl -j layers 2>/dev/null
}
greeter_drawn() { greeter_layers | grep -qE '"namespace": *"simurvan-greeter"'; }
# bin/greeter's own verdict: it saw the layer and said so (and wrote what
# it keeps) a moment after the layer is there.
greeter_seen() { greeter_drawn && [[ -n $(jline simurvan-greeter 'is on the screen') ]]; }
U() { # U CMD...: as saman in the session
    local sig
    sig=$(find "$urun/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2)
    runuser -u saman -- env XDG_RUNTIME_DIR="$urun" HYPRLAND_INSTANCE_SIGNATURE="$sig" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=$urun/bus" HOME=/home/saman "$@"
}
# The island and the rail, and the desktop's cover gone (ADR 0074) by its
# own word: it leaves $XDG_RUNTIME_DIR/simurvan-handoff-done as its windows
# close. Its layer not being listed is not enough: it is not listed before
# its first frame either, while the island and the rail already are, and
# a screen taken then catches the cover still up or fading (run
# 48349861918, gles2: desktop-gles.png the desktop under 10 % of the
# cover's night, no rail, no island). handoff-lib.sh's
# e2e_desktop_complete is the same for the ISO E2E.
shell_drawn() {
    local l
    l=$(U hyprctl -j layers 2>/dev/null)
    grep -qE '"namespace": *"simurvan-island"' <<<"$l" && grep -qE '"namespace": *"simurvan-rail"' <<<"$l" &&
        ! grep -qE '"namespace": *"simurvan-cover"' <<<"$l" && [[ -e $urun/simurvan-handoff-done ]]
}
logged_in() { [[ -n $(user_hypr) && -n $(user_qs) ]]; }
nautilus_pid() { U hyprctl -j clients 2>/dev/null | jq -r '.[] | select(.class == "org.gnome.Nautilus") | .pid' | head -n1; }
nautilus_up() { [[ -n $(nautilus_pid) ]]; }
jline() { # jline TAG REGEX: the journal's line of this boot
    journalctl -b --no-pager -o cat -t "$1" 2>/dev/null | grep -E -- "$2" | head -n1
}
gpu_line() { /usr/share/simurvan/bin/client-env --gpu; }
doctor_graphics() { "$@" simurvan doctor 2>&1 | grep -A1 -E '^\[(.ok.|warn|FAIL)\] graphics '; }

# The GPU matrix (gpu-x86_64.sh): each of QEMU's display devices and the
# driver the machine layer names for it: the driver of the card's PCI
# function. A virtio GPU's function is bound by virtio-pci; virtio_gpu
# drives the virtio device under it (checked apart below). Run
# 47098594508: machine.txt "gpu card1 virtio-pci 0x1af4".
# ramfb has no GPU at all: the firmware's framebuffer, driven by simpledrm
# (platform driver simple-framebuffer).
declare -A DRIVER=([std]=bochs-drm [bochs-display]=bochs-drm [virtio-vga]=virtio-pci
    [virtio-gpu-pci]=virtio-pci [qxl-vga]=qxl [ramfb]=simple-framebuffer)
mode=$(cat "$STATE/mode" 2>/dev/null)
[[ $mode == vmware || $mode == watchdog || $mode == login-fallback || $mode == gles2 || -n ${DRIVER[$mode]:-} ]] ||
    { fail "case" "'$mode': gpu-e2e-prep found no simurvan.e2e.case"; finish; }
stage=$(cat "$STATE/stage" 2>/dev/null || echo 1)
echo "$stage" >"$STATE/stage.now"
say "$mode, stage $stage; GPU: $(gpu_line)"

# ADR 0035 (amendment of 2026-12-03): on a virtio GPU, simurvan machine
# gpu-modules names virtio_gpu (the GPU's PCI function is bound by
# virtio-pci, and so is its DRM card's device; virtio_gpu drives the
# virtio device under it), and the fallback image built here, as the
# preset's fallback entry builds it (state.rs FALLBACK_BUILD), holds it.
# The image had it before too, through mkinitcpio's block hook; the
# FALLBACK lines say which hook added it.
fallback_has_virtio_gpu() {
    local fb=/tmp/e2e-fallback.img pci='' d mods drm t0=$SECONDS
    for d in /sys/bus/pci/devices/*; do
        [[ $(cat "$d/class" 2>/dev/null) == 0x03* ]] && pci+="$(basename "$(readlink -f "$d/driver" 2>/dev/null)") "
    done
    mods=$(simurvan machine gpu-modules 2>&1 | tr '\n' ' ')
    # What sysfs says about each card, for the record: its device's driver
    # and that driver's module link.
    for d in /sys/class/drm/card[0-9]*; do
        [[ $d == *-* ]] && continue
        say "FALLBACK $mode: $(basename "$d"): device $(readlink -f "$d/device" 2>&1), driver $(readlink "$d/device/driver" 2>&1), module link $(readlink "$d/device/driver/module" 2>&1)"
    done
    if ! mkinitcpio -v -k /boot/vmlinuz-linux -g "$fb" -S autodetect,kms -A simurvan-kms >/tmp/e2e-fallback.log 2>&1; then
        fail "fallback image on $mode" "mkinitcpio: $(tail -n 20 /tmp/e2e-fallback.log)"
        return
    fi
    # Which build hook put virtio-gpu in (mkinitcpio -v names each hook,
    # then what it adds).
    say "FALLBACK $mode: virtio-gpu added under: $(awk '/Running build hook/ {h=$NF} /virtio-gpu/ {print h; exit}' /tmp/e2e-fallback.log)"
    drm=$(lsinitcpio -l "$fb" 2>/dev/null | grep -E '/kernel/drivers/gpu/drm/.*\.ko' | sed 's,.*/,,; s,\.ko.*,,' | sort | tr '\n' ' ')
    say "FALLBACK $mode: the display's PCI driver: ${pci:-none}; simurvan machine gpu-modules: ${mods:-none}; the image's DRM modules: ${drm:-none}; $(stat -c %s "$fb") bytes, built in $((SECONDS - t0)) s"
    [[ " $mods " == *" virtio_gpu "* && " $drm " == *" virtio-gpu "* ]] &&
        pass "the fallback image built on $mode has virtio_gpu (simurvan machine gpu-modules: $mods)" ||
        fail "fallback image on $mode" "no virtio_gpu: gpu-modules '$mods'; its DRM modules '$drm'"
    rm -f -- "$fb"
}

# ------------------------------------------------------------- matrix
# One boot on the device: the machine layer names its driver and claims no
# quirk; the login screen draws with the GPU path (no software set) and
# its watchdog stays quiet; the password logs in; the shell's layers are
# up and its watchdog quiet; doctor says drawn with the GPU. The runner
# judges both screens by their pixels. QEMU's devices have no 3D here, so
# Mesa draws with llvmpipe: also the machine without a GPU.
if [[ -n ${DRIVER[$mode]:-} ]]; then
    want=${DRIVER[$mode]}
    m=$(cat /etc/simurvan/machine.txt 2>&1)
    grep -qP "^gpu\tcard[0-9]+\t$want\t" <<<"$m" && ! grep -q '^quirk' <<<"$m" &&
        grep -q '^# Nothing needed' /etc/simurvan/client.env && ! grep -qE 'LIBGL|QT_QUICK_BACKEND|GSK_RENDERER' /etc/simurvan/env.lua &&
        pass "the machine layer: $(grep -E '^(gpu|screen)' <<<"$m" | cut -f1-4 | tr '\t\n' '  ')(driver $want); no quirk, client.env needs nothing" ||
        fail "machine layer ($want)" "$m; $(cat /etc/simurvan/client.env /etc/simurvan/env.lua 2>&1)"
    if [[ $want == virtio-pci ]]; then
        v=$(find /sys/bus/virtio/drivers/virtio_gpu -maxdepth 1 -name 'virtio*' -printf '%f ' 2>/dev/null)
        [[ -n $v ]] && pass "virtio_gpu drives the GPU's virtio device ($v)" ||
            fail "virtio_gpu bound" "$(find /sys/bus/virtio/drivers -maxdepth 2 -printf '%P ' 2>&1)"
    fi
    if wait_for 90 greeter_seen; then
        pass "the greeter's layer is on the screen ($(jline simurvan-greeter 'is on the screen'))"
    else
        fail "greeter drawn" "$(greeter_layers); $(journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-qs -t simurvan-greeter-hyprland 2>&1 | tail -n 40)"
        greeter_crash
    fi
    [[ -z $(jline simurvan-greeter 'drew nothing|could not start') ]] && ! pgrep -x agreety >/dev/null &&
        pass "the greeter's watchdog stayed quiet" || fail "greeter watchdog" "$(journalctl -b --no-pager -t simurvan-greeter 2>&1)"
    qp=$(greeter_qs)
    [[ -n $qp ]] && not_in_software "$qp" && pass "the greeter (qs) draws with the GPU path: no software set" ||
        fail "greeter not in software" "pid $qp: $(environ "$qp" | grep -E 'LIBGL|QT_|GSK|SIMURVAN')"
    sleep 3   # the lights fade in
    shot "greeter-$mode"
    say "E2E-GREETER-READY"
    if wait_for 120 logged_in && wait_for 60 shell_drawn; then
        pass "the password logs in; the island and the rail are on the screen"
    else
        fail "login" "$(pgrep -a -u saman -f 'Hyprland|qs'); $(journalctl -b --no-pager -t simurvan-session 2>&1 | tail -n 30)"
    fi
    shell_verdict() { [[ -n $(jline simurvan-shell-watch 'the shell is on the screen|drew nothing') ]]; }
    wait_for 45 shell_verdict
    sw=$(jline simurvan-shell-watch 'the shell is on the screen')
    [[ -n $sw && -z $(jline simurvan-shell-watch 'drew nothing') ]] && pass "the shell's watchdog stayed quiet (${sw#the })" ||
        fail "shell watchdog" "$(journalctl -b --no-pager -t simurvan-shell-watch 2>&1)"
    sleep 2
    shot "desktop-$mode"
    d=$(doctor_graphics)
    grep -q "^\[ ok \] graphics  *drawn in software by the CPU: $want has no 3D" <<<"$d" &&
        pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    # Mesa's renderer on the card, opened as Hyprland opens it (GBM, EGL,
    # OpenGL ES): Hyprland's own log does not name it.
    card=$(grep -m1 -oP '^gpu\t\Kcard[0-9]+' <<<"$m")
    r=$(python3 /root/e2e/gl_renderer.py "/dev/dri/${card:-card0}" 2>/dev/null)
    say "RENDERER $mode: $r on /dev/dri/${card:-card0}; GPU: $(gpu_line)"
    # ADR 0050: what machine.txt said ahead (from the driver, the Rust
    # table NO_3D and virtio's virgl bit) is what Mesa did.
    said=$(grep -m1 -P "^render\t${card:-card0}\t" <<<"$m" | cut -f3)
    [[ $said == software && $r == llvmpipe* ]] &&
        pass "machine.txt said ${card:-card0} draws in software, and Mesa's renderer is llvmpipe" ||
        fail "render said ahead" "machine.txt: '$said'; Mesa: '$r'"
    [[ $want == virtio-pci ]] && fallback_has_virtio_gpu
    finish
fi

# ------------------------------------------------------------- vmware 1
agreety_up() { pgrep -x agreety >/dev/null; }
# SH-H1, ADR 0056: the greeter's text login runs the text session (a
# shell), never the desktop that just failed.
agreety_gives_a_shell() {
    local a
    a=$(tr '\0' ' ' </proc/"$(pgrep -x agreety | head -n1)"/cmdline 2>/dev/null)
    [[ $a == *"--cmd /usr/share/simurvan/bin/text-session"* ]] && pass "the greeter's text login gives a shell (agreety: $a)" ||
        fail "the text login's session" "agreety: $a"
}
# And a login at a text login gives a shell: the installed person's login
# shell on tty1 (what agetty's login and the text session start, with
# XDG_VTNR=1 as pam_systemd sets it) runs a command and returns; no
# start-hyprland in their ~/.bash_profile.
tty1_login_gives_a_shell() {
    local out
    out=$(XDG_VTNR=1 timeout 20 runuser -l saman -w XDG_VTNR -c 'echo shell-ok' 2>&1)
    if [[ $out == *shell-ok* ]] && ! grep -qF 'simurvan: start desktop' /home/saman/.bash_profile 2>/dev/null; then
        pass "a login on tty1 gives a shell, never the desktop again"
    else
        fail "a login on tty1" "$out; $(cat /home/saman/.bash_profile 2>&1)"
    fi
}
# ADR 0052: the display fallback's record and the boot entries it changes.
DISPLAY_REC=/var/lib/simurvan/display-fallback
LIMINE_CONF=/boot/limine/limine.conf
entries_have_nomodeset() { # every entry's command line has it
    local all n
    all=$(grep -cE '^\s*(kernel_)?cmdline:' "$LIMINE_CONF" 2>/dev/null)
    n=$(grep -E '^\s*(kernel_)?cmdline:' "$LIMINE_CONF" 2>/dev/null | grep -cw nomodeset)
    [[ ${all:-0} -gt 0 && $n == "$all" ]]
}
entries_have_nomodeset_any() { grep -E '^\s*(kernel_)?cmdline:' "$LIMINE_CONF" 2>/dev/null | grep -qw nomodeset; }
if [[ $mode == vmware && $stage == 1 ]]; then
    svga=$(grep -lx 0x0405 /sys/bus/pci/devices/*/device 2>/dev/null | while read -r f; do
        d=${f%/device}
        [[ $(cat "$d/vendor") == 0x15ad ]] && echo "${d##*/}"
    done | head -n1)
    [[ -n $svga ]] && pass "QEMU's VMware SVGA is on the PCI bus ($svga, 0x15ad:0x0405)" ||
        fail "VMware SVGA" "$(grep -H . /sys/bus/pci/devices/*/vendor 2>&1 | tr '\n' ' ')"
    kmsg=$(journalctl -k -b --no-pager -o cat 2>&1 | grep -E 'vmwgfx|pitchlock')
    printf '%s\n' "$kmsg" >>"$STATE/log"
    drivers=$(for d in /sys/class/drm/card*/device/driver; do readlink -f "$d"; done 2>/dev/null | xargs -r -n1 basename | sort -u | tr '\n' ' ')
    if [[ $drivers == *vmwgfx* ]]; then
        # A QEMU whose device vmwgfx takes: the machine layer's quirk.
        pass "vmwgfx drives the device (GPU: $(gpu_line))"
        grep -qP '^quirk\tvmwgfx: clients draw in software' /etc/simurvan/machine.txt &&
            pass "machine.txt names the quirk" || fail "machine.txt quirk" "$(cat /etc/simurvan/machine.txt)"
        [[ $(grep -v '^#' /etc/simurvan/client.env | tr '\n' ' ') == "${SOFT[*]} " ]] &&
            pass "client.env: the clients' software set" || fail "client.env" "$(cat /etc/simurvan/client.env)"
        grep -q no_hardware_cursors /etc/simurvan/env.lua && ! grep -qE 'LIBGL|QT_QUICK_BACKEND|GSK_RENDERER' /etc/simurvan/env.lua &&
            pass "env.lua (Hyprland's own) has the cursor and none of the software set" || fail "env.lua" "$(cat /etc/simurvan/env.lua)"
    else
        grep -q 'probe with driver vmwgfx failed with error -38' <<<"$kmsg" && grep -q 'Hardware has no pitchlock' <<<"$kmsg" &&
            pass "vmwgfx refuses QEMU's device: $(grep -m1 -o 'Hardware has no pitchlock' <<<"$kmsg"), probe error -38 (QEMU bug 1037606)" ||
            fail "vmwgfx refused, no pitchlock" "drivers: '$drivers'; $kmsg"
        [[ $(gpu_line) == none ]] && pass "and no DRM device is left (GPU: none)" || fail "no DRM device" "GPU: $(gpu_line)"
        ! grep -q '^quirk' /etc/simurvan/machine.txt && grep -q '^# Nothing needed' /etc/simurvan/client.env &&
            grep -q '^-- Nothing needed' /etc/simurvan/env.lua &&
            pass "the machine layer claims no vmwgfx quirk: client.env and env.lua need nothing" ||
            fail "machine layer" "$(cat /etc/simurvan/machine.txt /etc/simurvan/client.env /etc/simurvan/env.lua)"
    fi
    if wait_for 60 agreety_up; then
        tty=$(ps -o tty= -p "$(pgrep -x agreety | head -n1)" | tr -d ' ')
        [[ $tty == tty1 ]] && pass "the text login took tty1" || fail "text login on tty1" "agreety on '$tty'"
    else
        fail "text login" "no agreety; $(journalctl -b --no-pager -t simurvan-greeter 2>&1 | tail -n 20)"
    fi
    l=$(jline simurvan-greeter 'the graphical login (could not start|drew nothing)')
    [[ -n $l ]] && pass "the journal says why: $l" || fail "greeter journal line" "$(journalctl -b --no-pager -t simurvan-greeter 2>&1)"
    shot vmware-svga
    # ADR 0052: no picture at all, so the display fallback.
    grep -qx $'cause\tno-display' /run/simurvan/login/state && pass "the login is recorded with its cause: no-display" ||
        fail "login cause" "$(cat /run/simurvan/login/state 2>&1)"
    if wait_for 120 entries_have_nomodeset; then
        pass "the display fallback put nomodeset on every boot entry ($(jline simurvan-login 'display fallback: '))"
    else
        fail "display fallback" "$(journalctl -b --no-pager -t simurvan-login 2>&1 | tail -n 20); $(grep -n cmdline "$LIMINE_CONF" 2>&1)"
    fi
    grep -qx $'want\tfallback' "$DISPLAY_REC" && grep -qx $'cause\tno-display' "$DISPLAY_REC" && grep -qx $'added\tyes' "$DISPLAY_REC" &&
        pass "the record: fallback, no-display, put there by Simurvan" || fail "display record" "$(cat "$DISPLAY_REC" 2>&1)"
    simurvan state 2>&1 | grep -qE '^display +reboot' && pass "simurvan state: display after the next boot" ||
        fail "state display" "$(simurvan state 2>&1)"
    # The fallback restarts the machine by itself; this stage lets it.
    echo 2 >"$STATE/stage"
    sync
    say "E2E-STAGE-DONE 1"
    rm -f /etc/simurvan/e2e/hold-reboot
    sync
    sleep 120
    fail "the display fallback's restart" "no restart within 120 s: $(journalctl -b --no-pager -t simurvan-login 2>&1 | tail -n 10)"
    finish
fi

# ------------------------------------------------------------- vmware 2
if [[ $mode == vmware && $stage == 2 ]]; then
    l=$(journalctl -b -1 --no-pager -o cat -t simurvan-login 2>/dev/null | grep -m1 'restarting into the screen')
    [[ -n $l ]] && pass "the last boot restarted itself: $l" || fail "restart line" "$(journalctl -b -1 --no-pager -t simurvan-login 2>&1 | tail -n 10)"
    grep -qw nomodeset /proc/cmdline && pass "this boot has nomodeset" || fail "nomodeset" "$(cat /proc/cmdline)"
    [[ $(gpu_line) == simple-framebuffer* ]] && pass "vmwgfx stayed off: simpledrm drives the firmware's framebuffer (GPU: $(gpu_line))" ||
        fail "firmware framebuffer" "GPU: $(gpu_line); $(journalctl -k -b --no-pager -o cat 2>&1 | grep -E 'vmwgfx|simpledrm' | head -n 5)"
    grep -qP '^render\t\S+\tsoftware\tsimple-framebuffer has no 3D driver' /etc/simurvan/machine.txt &&
        pass "machine.txt: drawn in software on the firmware's framebuffer" || fail "machine.txt render" "$(cat /etc/simurvan/machine.txt)"
    if wait_for 90 greeter_seen; then
        pass "the greeter's layer is on the screen ($(jline simurvan-greeter 'is on the screen'))"
    else
        fail "greeter drawn on the firmware's framebuffer" "$(greeter_layers); $(journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-hyprland 2>&1 | tail -n 30)"
    fi
    grep -qx $'login\tgraphical' /run/simurvan/login/state && ! agreety_up && pass "the login is recorded graphical; no text login" ||
        fail "login record" "$(cat /run/simurvan/login/state 2>&1)"
    [[ ! -e /run/simurvan/login-root/display-asked ]] && pass "no new display fallback asked for" || fail "display asked again" "$(cat /run/simurvan/login-root/display-asked)"
    d=$(doctor_graphics)
    grep -q "^\[warn\] graphics .*the GPU's driver is kept off the display (nomodeset): the GPU's driver left no picture on the screen" <<<"$d" &&
        pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    sleep 3   # the lights fade in
    shot greeter-vmware-fb
    out=$(simurvan machine display-retry 2>&1)
    printf '%s\n' "$out" >>"$STATE/log"
    ! entries_have_nomodeset_any && [[ ! -e $DISPLAY_REC ]] &&
        pass "display-retry: nomodeset out of every entry, the record gone ($(tail -n1 <<<"$out"))" ||
        fail "display-retry" "$out; $(grep -n cmdline "$LIMINE_CONF" 2>&1)"
    # Boot 3: the set in a client.env of the person's own (no first line
    # from `simurvan machine detect`, so it keeps its hands off).
    { echo '# Mine: the clients draw in software (ADR 0036 E2E).'; printf '%s\n' "${SOFT[@]}"; } >/etc/simurvan/client.env
    next 3
fi

# ------------------------------------------------------------- vmware 3
if [[ $mode == vmware ]]; then
    ! grep -qw nomodeset /proc/cmdline && pass "after the retry, the GPU's driver again: no nomodeset" || fail "retry" "$(cat /proc/cmdline)"
    [[ $(grep -v '^#' /etc/simurvan/client.env | tr '\n' ' ') == "${SOFT[*]} " ]] && ! grep -q '^# Written by' /etc/simurvan/client.env &&
        pass "client.env is the person's own and was kept: the clients' software set" || fail "client.env kept" "$(cat /etc/simurvan/client.env)"
    ! grep -qE 'LIBGL|QT_QUICK_BACKEND|GSK_RENDERER' /etc/simurvan/env.lua &&
        pass "env.lua (Hyprland's own) has none of the software set" || fail "env.lua" "$(cat /etc/simurvan/env.lua)"
    if wait_for 90 greeter_seen; then
        pass "the greeter's layer is on the screen ($(jline simurvan-greeter 'is on the screen'))"
    else
        fail "greeter drawn" "$(greeter_layers); $(journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-qs 2>&1 | tail -n 30)"
    fi
    [[ -z $(jline simurvan-greeter 'drew nothing') ]] && ! agreety_up &&
        pass "the greeter's watchdog stayed quiet" || fail "greeter watchdog" "$(journalctl -b --no-pager -t simurvan-greeter 2>&1)"
    hp=$(greeter_hypr) qp=$(greeter_qs)
    [[ -n $qp ]] && in_software "$qp" && pass "the greeter (qs) draws in software" ||
        fail "greeter in software" "pid $qp: $(environ "$qp" | grep -E 'LIBGL|QT_|GSK|SIMURVAN')"
    [[ -n $hp ]] && not_in_software "$hp" && pass "the greeter's Hyprland does not" ||
        fail "greeter's Hyprland" "pid $hp: $(environ "$hp" | grep -E 'LIBGL|QT_QUICK|GSK')"
    [[ -n $qp ]] && has_env "$qp" "HOME=$grun/simurvan-greeter/home" && pass "the greeter has a home of its own ($grun/simurvan-greeter/home)" ||
        fail "greeter HOME" "$(environ "$qp" | grep '^HOME=')"
    nh=$(journalctl -b --no-pager -o cat -t simurvan-greeter-hyprland 2>/dev/null | wc -l)
    nq=$(journalctl -b --no-pager -o cat -t simurvan-greeter-qs 2>/dev/null | wc -l)
    ((nh > 0 && nq > 0)) && pass "the greeter's Hyprland ($nh lines) and qs ($nq lines) write to the journal" ||
        fail "greeter journal" "hyprland $nh lines, qs $nq lines"
    sleep 3   # the lights fade in
    shot greeter-client-env
    say "E2E-GREETER-READY"
    if wait_for 120 logged_in && wait_for 60 shell_drawn; then
        pass "the password logs in; the island and the rail are on the screen"
    else
        fail "login" "$(pgrep -a -u saman -f 'Hyprland|qs'); $(journalctl -b --no-pager -t simurvan-session 2>&1 | tail -n 30)"
    fi
    hp=$(user_hypr) qp=$(user_qs)
    [[ -n $qp ]] && in_software "$qp" && pass "the shell draws in software" ||
        fail "shell in software" "pid $qp: $(environ "$qp" | grep -E 'LIBGL|QT_|GSK|SIMURVAN')"
    [[ -n $hp ]] && not_in_software "$hp" && pass "the desktop's Hyprland does not" ||
        fail "desktop Hyprland" "pid $hp: $(environ "$hp" | grep -E 'LIBGL|QT_QUICK|GSK')"
    senv=$(U systemctl --user show-environment 2>&1)
    grep -qx LIBGL_ALWAYS_SOFTWARE=1 <<<"$senv" && grep -qx GSK_RENDERER=cairo <<<"$senv" &&
        pass "systemd's user manager (and so D-Bus activation) has the software set" || fail "systemd env" "$senv"
    # Its verdict, not its silence: shell-watch looks once a second, so
    # the journal line comes a moment after the layers are up (an earlier
    # run read it too soon and passed with "()"). It says one or the other
    # within its 30 s.
    shell_verdict() { [[ -n $(jline simurvan-shell-watch 'the shell is on the screen|drew nothing') ]]; }
    wait_for 45 shell_verdict
    sw=$(jline simurvan-shell-watch 'the shell is on the screen')
    [[ -n $sw && -z $(jline simurvan-shell-watch 'drew nothing') ]] && pass "the shell's watchdog stayed quiet (${sw#the })" ||
        fail "shell watchdog" "no verdict, or drew nothing: $(journalctl -b --no-pager -t simurvan-shell-watch 2>&1)"

    say "E2E-KEYS {super-e}"
    if wait_for 60 nautilus_up; then
        np=$(nautilus_pid)
        pass "Super+E opened Nautilus: a window in hyprctl clients (pid $np)"
        in_software "$np" && pass "Nautilus draws in software" || fail "Nautilus in software" "$(environ "$np" | grep -E 'LIBGL|QT_|GSK')"
        kill "$np"
        wait_for 20 bash -c '! kill -0 "$1" 2>/dev/null' _ "$np"
    else
        fail "Super+E opens Nautilus" "$(U hyprctl -j clients 2>&1 | head -c 1500); $(journalctl -b --no-pager -t simurvan-session 2>&1 | grep -i nautilus | tail -n 10)"
    fi
    out=$(U gdbus call --session --dest org.freedesktop.FileManager1 --object-path /org/freedesktop/FileManager1 \
        --method org.freedesktop.FileManager1.ShowFolders "['file:///home/saman']" "" 2>&1)
    if wait_for 60 nautilus_up; then
        np=$(nautilus_pid)
        pass "D-Bus activation (FileManager1.ShowFolders) opened Nautilus (pid $np)"
        in_software "$np" && pass "the D-Bus-started Nautilus draws in software" ||
            fail "D-Bus Nautilus in software" "$(environ "$np" | grep -E 'LIBGL|QT_|GSK')"
    else
        fail "D-Bus activation opens Nautilus" "$out; $(U hyprctl -j clients 2>&1 | head -c 1500)"
    fi
    shot desktop-client-env
    d=$(doctor_graphics)
    grep -q '^\[ ok \] graphics .*apps draw in software' <<<"$d" && pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    r=$(LIBGL_ALWAYS_SOFTWARE=1 python3 /root/e2e/gl_renderer.py /dev/dri/card0 2>/dev/null)
    say "RENDERER vmware: the apps in software: Mesa with LIBGL_ALWAYS_SOFTWARE gives $r; Qt Quick's software backend; GTK's cairo"
    finish
fi

# ---------------------------------------------------------------- gles2
if [[ $mode == gles2 && $stage == 1 ]]; then
    if wait_for 90 agreety_up; then
        tty=$(ps -o tty= -p "$(pgrep -x agreety | head -n1)" | tr -d ' ')
        [[ $tty == tty1 ]] && pass "no OpenGL ES 3.0: the greeter's text login took tty1" || fail "text login on tty1" "agreety on '$tty'"
    else
        fail "text login" "no agreety; $(journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-hyprland 2>&1 | tail -n 30)"
    fi
    agreety_gives_a_shell
    tty1_login_gives_a_shell
    l=$(jline simurvan-greeter-hyprland 'failed to create a context with either GLES3')
    [[ -n $l ]] && pass "Hyprland itself says so: $l" || fail "Hyprland's GLES line" "$(journalctl -b --no-pager -t simurvan-greeter-hyprland 2>&1 | tail -n 30)"
    grep -qx $'cause\tgles-below-3' /run/simurvan/login/state && pass "the login is recorded with its cause: gles-below-3" ||
        fail "login cause" "$(cat /run/simurvan/login/state 2>&1)"
    if wait_for 120 entries_have_nomodeset; then
        pass "the display fallback put nomodeset on every boot entry ($(jline simurvan-login 'display fallback: '))"
    else
        fail "display fallback" "$(journalctl -b --no-pager -t simurvan-login 2>&1 | tail -n 20); $(grep -n cmdline "$LIMINE_CONF" 2>&1)"
    fi
    grep -qx $'want\tfallback' "$DISPLAY_REC" && grep -qx $'cause\tgles-below-3' "$DISPLAY_REC" &&
        pass "the record: fallback, gles-below-3" || fail "display record" "$(cat "$DISPLAY_REC" 2>&1)"
    sleep 2
    [[ -z $(jline simurvan-login 'restarting into') ]] && pass "a picture is there: no restart" || fail "no restart" "$(jline simurvan-login 'restarting into')"
    shot text-login-gles
    next 2
fi
if [[ $mode == gles2 ]]; then
    grep -qw nomodeset /proc/cmdline && pass "this boot has nomodeset" || fail "nomodeset" "$(cat /proc/cmdline)"
    [[ $(gpu_line) == simple-framebuffer* ]] && pass "bochs-drm stayed off: simpledrm (GPU: $(gpu_line))" || fail "firmware framebuffer" "GPU: $(gpu_line)"
    if wait_for 90 greeter_seen; then
        pass "the greeter's layer is on the screen ($(jline simurvan-greeter 'is on the screen'))"
    else
        fail "greeter drawn" "$(greeter_layers); $(journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-hyprland 2>&1 | tail -n 30)"
    fi
    [[ -z $(jline simurvan-greeter 'gles2-only') ]] && pass "the test switch is not for the firmware's framebuffer" || fail "switch" "$(jline simurvan-greeter 'gles2-only')"
    sleep 3   # the lights fade in
    shot greeter-gles
    say "E2E-GREETER-READY"
    if wait_for 120 logged_in && wait_for 60 shell_drawn; then
        pass "the password logs in; the island and the rail are on the screen"
    else
        fail "login" "$(pgrep -a -u saman -f 'Hyprland|qs'); $(journalctl -b --no-pager -t simurvan-session 2>&1 | tail -n 30)"
    fi
    shot desktop-gles
    d=$(doctor_graphics)
    grep -q "^\[warn\] graphics .*the GPU's driver is kept off the display (nomodeset): the GPU has no OpenGL ES 3.0" <<<"$d" &&
        pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    r=$(python3 /root/e2e/gl_renderer.py /dev/dri/card0 2>/dev/null)
    say "RENDERER gles2: $r"
    [[ $r == *llvmpipe* ]] && pass "Mesa's renderer on the firmware's framebuffer: $r" || fail "renderer" "'$r'"
    finish
fi

# ----------------------------------------------------- login-fallback
# ADR 0050: Simurvan's text login on tty1 (simurvan-text-login.service:
# agetty with the reason and how to report it), each time judged by the
# screen too (text-login-greetd, text-login-watch).
text_login_up() {
    systemctl is-active --quiet simurvan-text-login.service &&
        [[ $(ps -o tty= -p "$(pgrep -x agetty | head -n1)" 2>/dev/null | tr -d ' ') == tty1 ]]
}
issue_says() { # issue_says WHY: the screen's text, as agetty shows it
    local f=/run/simurvan/login-root/text-login.issue
    grep -qxF "Why: $1 (GPU: $(gpu_line))" "$f" && grep -q '^Report it: log in, run simurvan doctor, send to github.com/simurlabs/os/issues$' "$f"
}
if [[ $mode == login-fallback && $stage == 1 ]]; then
    if wait_for 90 text_login_up; then
        pass "greetd could not start: Simurvan's text login took tty1"
    else
        fail "text login after greetd failed" "$(systemctl status greetd simurvan-text-login 2>&1 | tail -n 30)"
    fi
    r=$(systemctl show greetd -p Result --value)
    [[ $r == start-limit-hit ]] && pass "systemd gave up on greetd ($r), and its OnFailure= started it" || fail "greetd's result" "$r"
    issue_says "the login service (greetd) stopped: start-limit-hit" &&
        pass "the screen says why, names the GPU and how to report it" || fail "issue file" "$(cat /run/simurvan/login-root/text-login.issue 2>&1)"
    grep -qx $'login	text' /run/simurvan/login-root/state && pass "this boot's login is recorded: text" ||
        fail "login state" "$(cat /run/simurvan/login-root/state 2>&1)"
    # ADR 0055 (SH-C1): the text login's files are root's, in root's own
    # directory, never in the greeter's.
    o=$(stat -c '%U %a' /run/simurvan/login-root /run/simurvan/login-root/text-login.issue 2>&1 | tr '\n' ' ')
    [[ $o == "root 755 root 644 " ]] && pass "the text login's files are root's own ($o)" || fail "root's directory" "$o"
    [[ ! -e /run/simurvan/login/text-login.issue && ! -e /run/simurvan/login/reason ]] &&
        pass "nothing of root's in the greeter's directory" || fail "the greeter's directory" "$(ls -la /run/simurvan/login 2>&1)"
    tty1_login_gives_a_shell
    d=$(doctor_graphics)
    grep -q '^\[warn\] graphics .*fell back to the text login at this boot: the login service (greetd) stopped' <<<"$d" &&
        pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    shot text-login-greetd
    mv /usr/bin/greetd.e2e-off /usr/bin/greetd
    mkdir -p /etc/simurvan/e2e /etc/systemd/system/simurvan-login-watch.service.d
    : >/etc/simurvan/e2e/greeter-hangs
    printf '[Service]\nEnvironment=SIMURVAN_LOGIN_DEADLINE=30\n' >/etc/systemd/system/simurvan-login-watch.service.d/e2e.conf
    next 2
fi
if [[ $mode == login-fallback ]]; then
    if wait_for 120 text_login_up; then
        pass "the greeter hung: the text login took tty1"
    else
        fail "text login after the watch" "$(journalctl -b --no-pager -t simurvan-login -t simurvan-greeter 2>&1 | tail -n 20); $(systemctl status simurvan-login-watch 2>&1 | tail -n 10)"
    fi
    line=$(jline simurvan-login 'the login screen did not come up within 30 s')
    [[ -n $line ]] && pass "the watch says so: $line" || fail "watch journal line" "$(journalctl -b --no-pager -t simurvan-login 2>&1)"
    g0=$(systemctl show greetd -p ExecMainStartTimestampMonotonic --value)
    t1=$(systemctl show simurvan-text-login -p ExecMainStartTimestampMonotonic --value)
    if [[ -n $g0 && -n $t1 && $g0 != 0 && $t1 != 0 ]]; then
        after=$(((t1 - g0) / 1000000))
        ((after >= 30 && after <= 45)) && pass "the text login came $after s after greetd started (deadline 30 s)" ||
            fail "the watch's timing" "$after s"
    else
        fail "the watch's timing" "greetd '$g0', text login '$t1'"
    fi
    ! systemctl is-active --quiet greetd && pass "greetd was stopped for it" || fail "greetd stopped" "$(systemctl is-active greetd)"
    [[ -z $(greeter_hypr) ]] && pass "no greeter left on the display" || fail "greeter left" "$(pgrep -a -u greeter)"
    issue_says "the login screen did not come up within 30 s" &&
        pass "the screen says why and how to report it" || fail "issue file" "$(cat /run/simurvan/login-root/text-login.issue 2>&1)"
    shot text-login-watch
    rm -f /etc/simurvan/e2e/greeter-hangs /etc/systemd/system/simurvan-login-watch.service.d/e2e.conf
    finish
fi

# ----------------------------------------------------------- watchdog 1
if [[ $stage == 1 ]]; then
    gpu=$(gpu_line)
    agreety_up() { pgrep -x agreety >/dev/null; }
    if wait_for 90 agreety_up; then
        ap=$(pgrep -x agreety | head -n1)
        tty=$(ps -o tty= -p "$ap" | tr -d ' ')
        [[ $tty == tty1 ]] && pass "the greeter drew nothing: the text login took tty1" || fail "text login on tty1" "agreety on '$tty'"
        agreety_gives_a_shell
    else
        fail "text login" "no agreety; $(journalctl -b --no-pager -t simurvan-greeter 2>&1 | tail -n 20)"
    fi
    line=$(journalctl -b --no-pager -o short-monotonic -t simurvan-greeter 2>/dev/null | grep -F "the graphical login drew nothing (GPU: $gpu)" | head -n1)
    at=$(sed -n 's/^\[ *\([0-9.]*\)\].*/\1/p' <<<"$line")
    start=$(systemctl show greetd -p ExecMainStartTimestampMonotonic --value)
    if [[ -n $at && -n $start ]]; then
        after=$(awk -v a="$at" -v s="$start" 'BEGIN { printf "%.1f", a - s / 1000000 }')
        awk -v d="$after" 'BEGIN { exit !(d <= 30) }' &&
            pass "the journal says it, naming the GPU, $after s after greetd started: ${line#*: }" ||
            fail "journal line within 30 s" "$after s: $line"
    else
        fail "journal line" "line '$line', greetd start '$start'; $(journalctl -b --no-pager -t simurvan-greeter 2>&1)"
    fi
    [[ -z $(greeter_hypr) ]] && pass "the greeter's Hyprland was stopped" || fail "greeter Hyprland stopped" "$(pgrep -a -u greeter)"
    [[ $(cat /var/lib/simurvan/greeter/drew-nothing 2>/dev/null) == "$gpu" ]] &&
        pass "the next start's retry is remembered for this GPU" || fail "drew-nothing" "$(ls -la /var/lib/simurvan/greeter; cat /var/lib/simurvan/greeter/* 2>&1)"
    shot text-login
    d=$(doctor_graphics)
    grep -q '^\[warn\] graphics .*login screen drew nothing at its last start' <<<"$d" && pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics" "$d"
    rm -f /etc/simurvan/e2e/greeter-draws-nothing
    : >/etc/simurvan/e2e/shell-draws-nothing
    next 2
fi

# ----------------------------------------------------------- watchdog 2
gpu=$(gpu_line)
if wait_for 90 greeter_seen; then
    pass "the greeter is on the screen again ($(jline simurvan-greeter 'is on the screen'))"
else
    fail "greeter drawn" "$(greeter_layers); $(journalctl -b --no-pager -t simurvan-greeter 2>&1 | tail -n 20)"
fi
[[ -n $(jline simurvan-greeter "drew nothing at its last start \\(GPU: .*\\); trying once more with software rendering") ]] &&
    [[ -n $(jline simurvan-greeter 'drew with software rendering; kept for this GPU') ]] &&
    pass "the journal: retried in software, drew, kept for this GPU" || fail "retry journal" "$(journalctl -b --no-pager -t simurvan-greeter 2>&1)"
hp=$(greeter_hypr) qp=$(greeter_qs)
[[ -n $qp ]] && in_software "$qp" && pass "the retried greeter draws in software" || fail "retry in software" "$(environ "$qp" | grep -E 'LIBGL|QT_|GSK|SIMURVAN')"
[[ -n $hp ]] && not_in_software "$hp" && pass "its Hyprland does not" || fail "retry Hyprland" "$(environ "$hp" | grep -E 'LIBGL|QT_QUICK|GSK')"
[[ $(cat /var/lib/simurvan/greeter/software 2>/dev/null) == "$gpu" && ! -e /var/lib/simurvan/greeter/drew-nothing ]] &&
    pass "software rendering kept for this GPU ($gpu)" || fail "software kept" "$(ls -la /var/lib/simurvan/greeter; cat /var/lib/simurvan/greeter/* 2>&1)"
d=$(doctor_graphics)
grep -q '^\[warn\] graphics .*login screen draws in software' <<<"$d" && pass "doctor: $(head -n1 <<<"$d")" || fail "doctor graphics (greeter)" "$d"
sleep 3
shot greeter-software
# The shell's own watchdog is next: the login screen's memory would start
# this session in software already (bin/session), so it is forgotten
# first, as doctor's hint says to.
rm -f /var/lib/simurvan/greeter/software
say "E2E-GREETER-READY"
if wait_for 120 logged_in; then
    pass "the password logs in"
else
    fail "login" "$(pgrep -a -u saman); $(journalctl -b --no-pager -t simurvan-session 2>&1 | tail -n 20)"
fi
first=$(user_qs)
said() { [[ -n $(jline simurvan-shell-watch 'the desktop shell drew nothing \(GPU: .*\); restarting it with software rendering') ]]; }
if wait_for 75 said; then
    age=$(ps -o etimes= -p "$(user_hypr)" | tr -d ' ')
    ((age <= 45)) && pass "the shell drew nothing: shell-watch said so ${age} s after the desktop started: $(jline simurvan-shell-watch 'restarting')" ||
        fail "shell-watch in time" "${age} s"
else
    fail "shell-watch" "$(journalctl -b --no-pager -t simurvan-shell-watch -t simurvan-session 2>&1 | tail -n 30)"
fi
restarted() { local p; p=$(user_qs); [[ -n $p && $p != "$first" ]] && in_software "$p"; }
wait_for 20 restarted && pass "the shell was started again, in software (pid $first, then $(user_qs))" ||
    fail "shell restarted in software" "first $first now $(user_qs): $(environ "$(user_qs)" | grep -E 'LIBGL|QT_|GSK')"
hp=$(user_hypr)
[[ -n $hp ]] && not_in_software "$hp" && pass "the desktop's Hyprland still does not draw in software" || fail "desktop Hyprland" "$(environ "$hp" | grep -E 'LIBGL|QT_QUICK|GSK')"
# The notice reaches whoever serves notifications then (ADR 0194): mako,
# which D-Bus starts while the shell restarts and which the shell leaves
# alone while it shows something, or the shell itself, whose centre keeps
# it in its history.
shown_by() {
    U makoctl list 2>/dev/null | grep -F "The desktop shell drew nothing (GPU: $gpu)" | head -n1 | sed 's/^/mako: /'
    grep -oF "The desktop shell drew nothing (GPU: $gpu)" /home/saman/.local/state/simurvan/notifications.json 2>/dev/null | head -n1 | sed 's/^/the shell: /'
}
notified() { [[ -n $(shown_by) ]]; }
wait_for 10 notified && pass "a notification names the GPU: $(shown_by | head -n1)" ||
    fail "notification" "$(U makoctl list 2>&1 | head -c 1000); $(head -c 500 /home/saman/.local/state/simurvan/notifications.json 2>&1)"
either() { [[ -n $(jline simurvan-shell-watch 'drew nothing in software rendering either') ]]; }
wait_for 60 either && pass "then: software drew nothing either, and it says so" ||
    fail "second watch" "$(journalctl -b --no-pager -t simurvan-shell-watch 2>&1)"
st=$(cat /home/saman/.local/state/simurvan/shell-drew-nothing 2>/dev/null)
grep -qxF "gpu	$gpu" <<<"$st" && grep -qx 'result	nothing' <<<"$st" && pass "kept for doctor: $(tr '\t\n' ' ;' <<<"$st")" || fail "shell state" "$st"
d=$(doctor_graphics runuser -u saman -- env HOME=/home/saman)
grep -q '^\[warn\] graphics .*desktop shell drew nothing, in software too' <<<"$d" && pass "doctor (as saman): $(head -n1 <<<"$d")" || fail "doctor graphics (shell)" "$d"
! pgrep -x agreety >/dev/null && pass "no text login on this boot" || fail "text login" "agreety is running"
rm -f /etc/simurvan/e2e/shell-draws-nothing
finish
