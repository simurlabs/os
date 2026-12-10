#!/usr/bin/env bash
# The ISO's boot as a person sees it, frame by frame (ADR 0070): the ISO
# unchanged (no script=, no serial console), booted as a CD through its own
# Limine in an x86_64 UEFI VM, so tty1's login starts the installer as on
# a real machine. The screen is taken every BOOTFRAMES_EVERY seconds for
# BOOTFRAMES_SECONDS, once per screen size, and each one sorted
# (check_handoff.py's kinds) into WORK/shots/SIZE/boot.tsv with the time it
# was asked for. Each size passes when:
#
#   * the Simurgh shows (check_splash.py) within BOOTFRAMES_FIRST_LIGHT
#     seconds of power-on (10): first light comes from the firmware's
#     framebuffer, not after the GPU driver;
#   * from first light to the installer's first frame every frame is the
#     Simurgh: no black frame (the GPU driver taking the screen over, the
#     boot screen quitting) and no flat night, except the night of the
#     handover itself, at most BOOTFRAMES_HANDOVER seconds (1.5) right before
#     the installer;
#   * no frame after first light is black, no two frames from first light
#     to the installer are more than 0.75 s apart (check_handoff.py
#     MAX_GAP: a black frame cannot fall between them), and the last frame
#     is neither the boot screen nor black: the installer was reached in
#     time.
#
# The screens are taken as raw PPM, never PNG: QEMU encodes a PNG
# screendump in its main thread with the big lock held, and every disk
# read and port write the guest makes waits for it. At ten a second that
# was most of QEMU's main loop at 2560x1600 (run 48280607667: four screens
# a second came at 2560x1600, six at 1920x1080, seven and a half at
# 1024x768), and the boot it watched slowed with the screen's size: the
# firmware's screen held until 7.3, 9.1 and 12 s. A PPM is the screen's
# bytes. The screens where the kind changes, and every black one, are kept
# as PNG beside the TSV (written here, not by QEMU): the CI artifact
# boot-frames (WORK/shots/SIZE/).
#
#   tests/e2e/bootframes-x86_64.sh ISO WORK_DIR [WxH...]   (default: 1024x768 1920x1080)
#
# Needs qemu-system-x86 ovmf python3; /dev/kvm for speed.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
SIZES=("$@")
((${#SIZES[@]})) || SIZES=(1024x768 1920x1080)
# With KVM the installer's first screen comes 40 to 50 s after power-on
# (ADR 0035's live boots); the watch goes on past it.
SECONDS_EACH=${BOOTFRAMES_SECONDS:-120}
# Every tenth of a second: a black frame of a few frames still shows.
EVERY=${BOOTFRAMES_EVERY:-0.1}
FIRST_LIGHT=${BOOTFRAMES_FIRST_LIGHT:-10}
HANDOVER=${BOOTFRAMES_HANDOVER:-1.5}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")
say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
e2e_accel

# verdict TSV: the conditions above on the screens in TSV, in order
# (check_handoff.py --boot).
verdict() {
    python3 "$HERE/check_handoff.py" --boot "$1" "$FIRST_LIGHT" "$HANDOVER"
}

failed=()
# DIAGNOSTIC (diag/live-iso-black): each size BOOTFRAMES_REPEAT times, the
# guest's serial port in a file whose BS-* lines are marked in the TSV.
REPEAT=${BOOTFRAMES_REPEAT:-1}
MARKS=BS-VARIANT-A,BS-VARIANT-B,BS-CON2FB,BS-START,BS-NIGHT,BS-BIND1,BS-DEACT,BS-DSTATE,BS-TEXT,BS-GONE,BS-QUITSENT,BS-QUIT,BS-BIND2,BS-END
runs=()
for ((i = 1; i <= REPEAT; i++)); do for size in "${SIZES[@]}"; do runs+=("$size#$i"); done; done
for run in "${runs[@]}"; do
    size=${run%#*}
    [[ $size =~ ^([0-9]+)x([0-9]+)$ ]] || die "not a screen size: $size"
    shots=$WORK/shots/$size-${run#*#} sock=$WORK/qmp-$size.sock
    rm -rf -- "$shots" "$sock" && mkdir -p -- "$shots"
    cp -- "${code/CODE/VARS}" "$WORK/vars-$size.fd"
    say "booting the ISO unchanged at $size, a frame every $EVERY s for $SECONDS_EACH s"
    # The watch (QMP_WATCH, PPM) takes every screen; no serial line ends
    # it (the log is empty), QEMU's exit does. One PNG of the first screen
    # only (an interval longer than the watch).
    : >"$shots/serial.log"
    QMP_WATCH="$shots/boot.tsv" QMP_WATCH_EVERY="$EVERY" QMP_WATCH_MARKS="$MARKS" QMP_WATCH_UNTIL=BS-NEVER \
        python3 "$HERE/qmp_shots.py" "$sock" "$shots" boot 86400 "$shots/serial.log" &
    shooter=$!
    rc=0
    # The display's preferred mode is the size; the firmware and Limine
    # keep the firmware's own until the kernel's driver takes it. 64 MiB of
    # video memory: a HiDPI size (2560x1600) does not fit QEMU's 16.
    timeout "$SECONDS_EACH" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars-$size.fd" \
        -cdrom "$ISO" -boot d \
        -vga none -device "VGA,xres=${BASH_REMATCH[1]},yres=${BASH_REMATCH[2]},edid=on,vgamem_mb=64" \
        -serial "file:$shots/serial.log" \
        -display none -no-reboot || rc=$?
    wait "$shooter" 2>/dev/null || true
    [[ $rc == 0 || $rc == 124 ]] || { say "FAIL $run: QEMU exited with $rc"; failed+=("$run"); continue; }
    if why=$(verdict "$shots/boot.tsv" 2>&1); then
        say "PASS $run: $why"
    else
        say "FAIL $run: $why"
        failed+=("$run")
    fi
done
((${#failed[@]} == 0)) || die "the boot from power-on to the installer failed at: ${failed[*]}"
say "PASS the boot from power-on to the installer at ${SIZES[*]}"
