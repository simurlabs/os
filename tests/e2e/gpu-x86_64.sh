#!/usr/bin/env bash
# End-to-end test of how the login screen and the desktop draw (ADR 0036)
# on x86_64 UEFI (QEMU + OVMF). The ISO installs Simurvan unattended once
# (gpu-live.sh); each case then boots its own copy-on-write layer over that
# installed disk (qcow2 backing file, so no case reinstalls and none sees
# another's changes) and gpu-guest.sh checks it. The case reaches the guest
# as an SMBIOS OEM string (a systemd credential), read before greetd starts
# by gpu-e2e-prep.service.
#
#   watchdog  QEMU's standard VGA, with a test-only file that makes the
#             greeter (then the shell) run and show nothing: boot 1 ends at
#             the text login on tty1 with the journal line; boot 2 retries
#             the greeter in software and keeps it for the GPU; after the
#             login the shell is restarted once in software and doctor says so
#   vmware    boot 1 on QEMU's VMware SVGA (-device vmware-svga). QEMU's
#             device has no pitchlock, so Linux's vmwgfx refuses it (probe
#             error -38, "Hardware has no pitchlock"; QEMU bug 1037606,
#             "Won't Fix") and takes the firmware's framebuffer with it:
#             there is no DRM device at all. What that boot proves is what
#             QEMU allows: the device is there, vmwgfx refused it, the
#             machine layer claims no vmwgfx quirk, and the greeter, whose
#             Hyprland cannot start, gives the text login with its journal
#             line. With no picture at all, the display fallback (ADR 0052)
#             puts nomodeset on the next boot's entries and restarts the
#             machine by itself (its restart held by a test-only file until
#             this boot's checks are done). Boot 2, on the same VMware SVGA
#             with nomodeset: vmwgfx stays off, simpledrm drives OVMF's
#             framebuffer and the greeter draws (judged); doctor says so;
#             `simurvan machine display-retry` takes nomodeset out again.
#             Boot 3, on the standard VGA, has the software set in a
#             client.env of the person's own (the file vmwgfx would get from
#             `simurvan machine detect`, minus its first line): the greeter's
#             qs, the shell and Nautilus (Super+E, then D-Bus activation)
#             draw in software, neither Hyprland does, the greeter's pixels
#             are judged, doctor says so. That vmwgfx yields this file is
#             proven by the Rust tests on a vmwgfx sysfs.
#
#   gles2     a GPU with no OpenGL ES 3.0 (ADR 0052), on QEMU's standard VGA:
#             a test-only file gives the greeter's Hyprland Mesa's own
#             MESA_GLES_VERSION_OVERRIDE=2.0, whose EGL then refuses a 3.0
#             context as a GLES 2 driver does, except on the firmware's
#             framebuffer. Boot 1: Hyprland says so and ends, the greeter's
#             text login says what the next start does (judged), the
#             display fallback puts nomodeset on the next boot's entries.
#             Boot 2: simpledrm, llvmpipe: the greeter draws, the password
#             logs in, the desktop draws (judged), doctor says why.
#
#   login-fallback
#             the login's safety net (ADR 0050), on QEMU's standard VGA.
#             Boot 1: greetd cannot start (its binary taken away, as a
#             broken update could): systemd gives up on it and its
#             OnFailure= puts Simurvan's text login on tty1, which says why
#             and how to report it. Boot 2: greetd is back and the greeter
#             hangs before anything is on the screen (test-only file): the
#             login watch's deadline (30 s here, 90 s on a person's
#             machine) passes and the text login takes tty1 from greetd.
#             Both screens are judged as a readable text login.
#
#   std, virtio-vga, virtio-gpu-pci, qxl-vga, bochs-display, ramfb
#             the GPU matrix: one boot on that QEMU display device. The
#             machine layer names the driver Linux bound and claims no
#             quirk; the greeter draws with the GPU path, the password logs
#             in, the shell is up, both watchdogs stay quiet. QEMU gives
#             these devices no 3D, so Mesa draws with llvmpipe: the machine
#             without a GPU too. machine.txt said so ahead (ADR 0050: its
#             render line, "software") and doctor says drawn in software;
#             the job holds that line to Mesa's renderer on the card.
#             ramfb is a display with no GPU at all: the firmware's
#             framebuffer (OVMF's, through QEMU's ramfb), which Linux drives
#             with simpledrm; what a GPU no driver takes, or nomodeset, gives.
#
# Every screen named is QEMU's screendump, judged here by its pixels
# (check_greeter.py, check_desktop.py). The cases run side by side,
# GPU_E2E_JOBS (2) at a time; WORK_DIR/summary.md (and the job's summary
# on GitHub) says per case how it drew, with which renderer, how long.
#
#   tests/e2e/gpu-x86_64.sh ISO WORK_DIR [CASE...]   (default: every case)
#
# Needs qemu-system-x86 ovmf libarchive-tools util-linux python3 (and, on
# Debian and Ubuntu, qemu-system-modules-spice for qxl-vga), and
# /dev/kvm. The disks are files in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
CASES=("$@")
MATRIX=(std virtio-vga virtio-gpu-pci qxl-vga bochs-display ramfb)
SPECIAL=(watchdog vmware login-fallback gles2)
((${#CASES[@]})) || CASES=("${SPECIAL[@]}" "${MATRIX[@]}")
# Each boot's display: QEMU's options, one boot per |.
gpu_of() {
    case $1 in
        watchdog | login-fallback | gles2) echo "-vga std|-vga std" ;;
        vmware) echo "-vga none -device vmware-svga|-vga none -device vmware-svga|-vga std" ;;
        std) echo "-vga std" ;;
        *) echo "-vga none -device $1" ;;
    esac
}
for c in "${CASES[@]}"; do
    [[ " ${SPECIAL[*]} ${MATRIX[*]} " == *" $c "* ]] ||
        { echo "error: a case is one of ${SPECIAL[*]} ${MATRIX[*]}, not '$c'" >&2; exit 2; }
done
# A normal install takes about 100 s and a boot 30 to 80 s (run 47066123228).
TIMEOUT=${GPU_E2E_TIMEOUT:-480}
BOOT_TIMEOUT=${GPU_E2E_BOOT_TIMEOUT:-300}
# A matrix case is one boot to the desktop: about 60 s.
MATRIX_TIMEOUT=${GPU_E2E_MATRIX_TIMEOUT:-200}
limit_of() { [[ " ${SPECIAL[*]} " == *" $1 "* ]] && echo "$BOOT_TIMEOUT" || echo "$MATRIX_TIMEOUT"; }
# The variable that sets a VM's limit, for the message when it is hit
# (NAME: install, or CASE-bootN).
limit_var_of() {
    case $1 in
        install) echo GPU_E2E_TIMEOUT ;;
        vmware-* | watchdog-* | login-fallback-* | gles2-*) echo GPU_E2E_BOOT_TIMEOUT ;;
        *) echo GPU_E2E_MATRIX_TIMEOUT ;;
    esac
}
JOBS=${GPU_E2E_JOBS:-2}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${code/CODE/VARS}
label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"

# The password the installer sets, and the login screen test types.
E2E_PASSWORD=simurvan-e2e
rm -rf -- "$WORK/www" "$WORK/iso" "$WORK/shots" "$WORK"/*.log
mkdir -p -- "$WORK/www/shots" "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script gpu "$WORK/www/live.sh"
install -m755 "$HERE/gpu-guest.sh" "$WORK/www/gpu-guest.sh"
install -m755 "$HERE/gl_renderer.py" "$WORK/www/gl_renderer.py"
install -m644 "$HERE/gpu-e2e.service" "$WORK/www/gpu-e2e.service"
install -m644 "$HERE/gpu-e2e-prep.service" "$WORK/www/gpu-e2e-prep.service"
cat >"$WORK/www/answers" <<ANS
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=$E2E_PASSWORD
HOSTNAME=simurvan-gpu
TIMEZONE=UTC
ANS
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

e2e_accel
vm() { # vm NAME DISK VARS LIMIT [qemu args...]: serial log $WORK/NAME.log, screens in $WORK/shots
    local name=$1 disk=$2 nvram=$3 limit=$4 shooter sock=$WORK/qmp-$1.sock rc=0
    shift 4
    rm -f -- "$sock"
    # Types the password once the guest says the login screen is up, takes
    # the screens the guest asks for (E2E-SHOT) and types its keys
    # (E2E-KEYS). The answers set no keyboard: US English.
    QMP_LAYOUT=us QMP_SHOT_ACKS=$WORK/www/shots python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 2 \
        "$WORK/$name.log" E2E-GREETER-READY "$E2E_PASSWORD" &
    shooter=$!
    timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$nvram" \
        -drive "file=$disk,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$WORK/$name.log" -no-reboot "$@" || rc=$?
    wait "$shooter" 2>/dev/null || true
    e2e_time_limit "$name" "$rc" "$limit" "$(limit_var_of "$name")" "$WORK/host.log"
}

t0=$SECONDS
base=$WORK/base.qcow2
rm -f -- "$base" "$WORK"/case-*.qcow2
qemu-img create -q -f qcow2 "$base" 30G
cp -- "$vars" "$WORK/base-vars.fd"
say "installing once for ${CASES[*]} (serial log: $WORK/install.log)"
vm install "$base" "$WORK/base-vars.fd" "$TIMEOUT" -cdrom "$ISO" \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
grep -a 'GPU-E2E' "$WORK/install.log" || true
grep -aq 'GPU-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
! grep -aq 'GPU-E2E: FAIL' "$WORK/install.log" || die "a step on the live ISO failed"
say "installed in $((SECONDS - t0)) s"

# The screens are judged here, by their pixels.
judge() { # judge NAME CHECKER [ARGS]: 0 when the screen is what it should be
    local f=$WORK/shots/$1.png
    if [[ ! -s $f ]]; then
        echo "E2E: FAIL screen $1: not taken" | tee -a "$WORK/host.log"
        return 1
    elif python3 "$HERE/$2" "$f" "${@:3}" | tee -a "$WORK/host.log"; then
        echo "E2E: PASS screen $1 is what it should be (its pixels)" | tee -a "$WORK/host.log"
    else
        echo "E2E: FAIL screen $1 is not what it should be (its pixels): shots/$1.png in the artifact gpu-e2e" | tee -a "$WORK/host.log"
        return 1
    fi
}
describe() { # describe NAME: what the screen shows, judged by nothing
    local f=$WORK/shots/$1.png
    [[ -s $f ]] || { echo "E2E: NOTE screen $1: not taken" | tee -a "$WORK/host.log"; return 0; }
    echo "E2E: NOTE screen $1: $(python3 "$HERE/check_greeter.py" "$f" --text-login 2>&1 | head -n1)" | tee -a "$WORK/host.log"
}

run_case() { # run_case CASE: its boots on its own layer; $WORK/result-CASE
    local case=$1 c0=$SECONDS disk=$WORK/case-$1.qcow2 ok=0 n log b0 gpus gpu
    qemu-img create -q -f qcow2 -b "$base" -F qcow2 "$disk"
    cp -- "$WORK/base-vars.fd" "$WORK/vars-$case.fd"
    # Read in the guest as the credential simurvan.e2e.case (gpu-e2e-prep).
    local oem=(-smbios "type=11,value=io.systemd.credential:simurvan.e2e.case=$case")
    IFS='|' read -r -a gpus <<<"$(gpu_of "$case")"
    for n in $(seq 1 "${#gpus[@]}"); do
        read -r -a gpu <<<"${gpus[n - 1]}"
        log=$case-boot$n
        say "$case: boot $n from the disk, ${gpu[*]} (serial log: $WORK/$log.log)"
        b0=$SECONDS
        vm "$log" "$disk" "$WORK/vars-$case.fd" "$(limit_of "$case")" "${oem[@]}" "${gpu[@]}"
        say "$case: boot $n took $((SECONDS - b0)) s"
        if grep -aq 'E2E-RESULT' "$WORK/$log.log"; then
            grep -aq 'E2E-RESULT PASS' "$WORK/$log.log" && ok=1
            break
        fi
        grep -aq "E2E-STAGE-DONE $n" "$WORK/$log.log" || { say "$case: boot $n did not finish its stage"; break; }
    done
    grep -ah 'E2E: ' "$WORK/$case"-boot*.log 2>/dev/null | sed 's/^.*E2E: /E2E: /' || true
    local outcome renderer
    case $case in
        vmware)
            describe vmware-svga
            judge greeter-vmware-fb check_greeter.py || ok=0
            judge greeter-client-env check_greeter.py || ok=0
            judge desktop-client-env check_desktop.py || ok=0
            # Boot 1's screen is described, not judged: vmwgfx took the
            # firmware's framebuffer before it refused the device, so no
            # framebuffer is left for any text to show; boot 2 is the
            # display fallback's (ADR 0052).
            outcome="fallback: vmwgfx refuses QEMU's device and leaves no picture; the display fallback restarted into nomodeset and the greeter drew on the firmware's framebuffer; after the retry, boot 3 (standard VGA, the software set) drew"
            ;;
        gles2)
            judge text-login-gles check_greeter.py --text-login || ok=0
            judge greeter-gles check_greeter.py || ok=0
            judge desktop-gles check_desktop.py || ok=0
            outcome="fallback: no OpenGL ES 3.0 (Mesa's override): the text login said so; the next boot, nomodeset, drew the greeter and the desktop on the firmware's framebuffer"
            ;;
        login-fallback)
            judge text-login-greetd check_greeter.py --text-login || ok=0
            judge text-login-watch check_greeter.py --text-login || ok=0
            outcome="fallback: greetd failed, then a hung greeter: Simurvan's text login took tty1 both times"
            ;;
        watchdog)
            judge text-login check_greeter.py --text-login || ok=0
            judge greeter-software check_greeter.py || ok=0
            outcome="fallback by its test file: the text login, then the greeter in software drew"
            ;;
        *)
            judge "greeter-$case" check_greeter.py || ok=0
            judge "desktop-$case" check_desktop.py || ok=0
            outcome=drew
            ((ok)) || outcome="did not draw as it should"
            ;;
    esac
    renderer=$(grep -ah -m1 'E2E: RENDERER ' "$WORK/$case"-boot*.log 2>/dev/null | tr -d '\r' | sed 's/^.*E2E: RENDERER [^:]*: //' || true)
    if ((ok)); then
        say "$case: PASS in $((SECONDS - c0)) s"
    else
        say "$case: FAIL after $((SECONDS - c0)) s"
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$case" "$( ((ok)) && echo PASS || echo FAIL)" "$((SECONDS - c0))" "$outcome" "${renderer:--}" >"$WORK/result-$case"
}

# The cases run side by side, JOBS at a time (each VM 2 CPUs, 4 GiB: a
# GitHub runner has 4 and 16), longest first.
rm -f -- "$WORK"/result-*
t1=$SECONDS
pids=()
for case in "${CASES[@]}"; do
    while ((${#pids[@]} >= JOBS)); do
        wait -n "${pids[@]}" || true
        alive=()
        for p in "${pids[@]}"; do kill -0 "$p" 2>/dev/null && alive+=("$p"); done
        pids=("${alive[@]}")
    done
    run_case "$case" > >(sed -u "s/^/[$case] /") 2>&1 &
    pids+=("$!")
done
wait "${pids[@]}" 2>/dev/null || true
say "the cases ran in $((SECONDS - t1)) s, $JOBS at a time"

failed=()
{
    printf '| GPU case | result | outcome | renderer | seconds |\n|---|---|---|---|---|\n'
    for case in "${CASES[@]}"; do
        if [[ -s $WORK/result-$case ]]; then
            IFS=$'\t' read -r _ r secs outcome renderer <"$WORK/result-$case"
        else
            r=FAIL secs=- outcome="no result" renderer=-
        fi
        [[ $r == PASS ]] || failed+=("$case")
        printf '| %s | %s | %s | %s | %s |\n' "$case" "$r" "$outcome" "$renderer" "$secs"
    done
} >"$WORK/summary.md"
cat "$WORK/summary.md"
[[ -n ${GITHUB_STEP_SUMMARY:-} ]] && { echo "### How each GPU drew (gpu-x86_64.sh)"; cat "$WORK/summary.md"; } >>"$GITHUB_STEP_SUMMARY"

if ((${#failed[@]})); then
    for f in "$WORK"/install.log "$WORK"/*-boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 120 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    die "failed: ${failed[*]} (in $((SECONDS - t0)) s)"
fi
say "PASS: ${CASES[*]} in $((SECONDS - t0)) s"
