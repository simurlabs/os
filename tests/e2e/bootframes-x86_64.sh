#!/usr/bin/env bash
# The ISO's boot as a person sees it, frame by frame (ADR 0070): the ISO
# unchanged (no script=, no serial console), booted as a CD through its own
# Limine in an x86_64 UEFI VM, so tty1's login starts the installer as on
# a real machine. The screen is taken every BOOTFRAMES_EVERY seconds (only
# frames that changed are kept) for BOOTFRAMES_SECONDS, once per screen
# size. Each size passes when:
#
#   * a frame shows Simurvan's boot screen (check_splash.py);
#   * no frame after the first boot screen is black: the Simurgh hands the
#     screen to the installer without a black frame;
#   * the last frame is neither the boot screen nor black: the installer
#     was reached in time.
#
# The frames are the CI artifact boot-frames (WORK/shots/SIZE/).
#
#   tests/e2e/bootframes-x86_64.sh ISO WORK_DIR [WxH...]   (default: 1024x768 1920x1080)
#
# Needs qemu-system-x86 ovmf python3 and Pillow (tests/e2e/requirements.txt);
# /dev/kvm for speed.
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
EVERY=${BOOTFRAMES_EVERY:-0.25}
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

# verdict DIR: the three conditions above on the frames in DIR, in order.
verdict() {
    python3 - "$HERE" "$1" <<'PY'
import os, sys
from PIL import Image
sys.path.insert(0, sys.argv[1])
from check_handoff import kind_of

d = sys.argv[2]
frames = sorted(f for f in os.listdir(d) if f.endswith(".png"))
if not frames:
    sys.exit("no frame was taken")
kinds = []
for f in frames:
    with Image.open(os.path.join(d, f)) as im:
        kinds.append(kind_of(im.width, im.height, im.convert("RGB").tobytes())[0])
path = []
for f, k in zip(frames, kinds):
    if not path or path[-1][1] != k:
        path.append((f, k))
shown = " -> ".join(f"{k} ({f})" for f, k in path)
if "splash" not in kinds:
    sys.exit(f"the boot screen never showed: {shown}")
first = kinds.index("splash")
black = [f for f, k in zip(frames[first:], kinds[first:]) if k == "black"]
if black:
    sys.exit(f"black after the boot screen: {', '.join(black)}; {shown}")
if kinds[-1] in ("splash", "black"):
    sys.exit(f"the installer was not reached (the last frame is {kinds[-1]}): {shown}")
print(f"{len(frames)} frames: {shown}")
PY
}

failed=()
for size in "${SIZES[@]}"; do
    [[ $size =~ ^([0-9]+)x([0-9]+)$ ]] || die "not a screen size: $size"
    shots=$WORK/shots/$size sock=$WORK/qmp-$size.sock
    rm -rf -- "$shots" "$sock" && mkdir -p -- "$shots"
    cp -- "${code/CODE/VARS}" "$WORK/vars-$size.fd"
    say "booting the ISO unchanged at $size, a frame every $EVERY s for $SECONDS_EACH s"
    python3 "$HERE/qmp_shots.py" "$sock" "$shots" boot "$EVERY" &
    shooter=$!
    rc=0
    # The display's preferred mode is the size; the firmware and Limine
    # keep the firmware's own until the kernel's driver takes it.
    timeout "$SECONDS_EACH" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars-$size.fd" \
        -cdrom "$ISO" -boot d \
        -vga none -device "VGA,xres=${BASH_REMATCH[1]},yres=${BASH_REMATCH[2]},edid=on" \
        -display none -no-reboot || rc=$?
    wait "$shooter" 2>/dev/null || true
    [[ $rc == 0 || $rc == 124 ]] || { say "FAIL $size: QEMU exited with $rc"; failed+=("$size"); continue; }
    if why=$(verdict "$shots" 2>&1); then
        say "PASS $size: $why"
    else
        say "FAIL $size: $why"
        failed+=("$size")
    fi
done
((${#failed[@]} == 0)) || die "the boot from power-on to the installer failed at: ${failed[*]}"
say "PASS the boot from power-on to the installer at ${SIZES[*]}"
