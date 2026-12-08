#!/usr/bin/env bash
# The ISO's boot as a person sees it, frame by frame (ADR 0070): the ISO
# unchanged (no script=, no serial console), booted as a CD through its own
# Limine in an x86_64 UEFI VM, so tty1's login starts the installer as on
# a real machine. The screen is taken every BOOTFRAMES_EVERY seconds (only
# frames that changed are kept) for BOOTFRAMES_SECONDS, once per screen
# size. Each size passes when:
#
#   * the Simurgh shows (check_splash.py) within BOOTFRAMES_FIRST_LIGHT
#     seconds of power-on (10): first light comes from the firmware's
#     framebuffer, not after the GPU driver;
#   * from first light to the installer's first frame every frame is the
#     Simurgh: no black frame (the GPU driver taking the screen over, the
#     boot screen quitting) and no flat night, except the night of the
#     handover itself, at most BOOTFRAMES_HANDOVER seconds (1.5) right before
#     the installer;
#   * no frame after first light is black, and the last frame is neither
#     the boot screen nor black: the installer was reached in time.
#
# Times are the frames' own (each PNG is written when it is taken), from
# the first frame. The frames are the CI artifact boot-frames
# (WORK/shots/SIZE/).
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

# verdict DIR: the conditions above on the frames in DIR, in order.
verdict() {
    python3 - "$HERE" "$1" "$FIRST_LIGHT" "$HANDOVER" <<'PY'
import os, sys
from PIL import Image
sys.path.insert(0, sys.argv[1])
from check_handoff import kind_of

d = sys.argv[2]
first_light_max = float(sys.argv[3])
handover_max = float(sys.argv[4])
frames = sorted(f for f in os.listdir(d) if f.endswith(".png") and not f.startswith("."))
if not frames:
    sys.exit("no frame was taken")
t0 = os.path.getmtime(os.path.join(d, frames[0]))
kinds, times = [], []
for f in frames:
    p = os.path.join(d, f)
    times.append(os.path.getmtime(p) - t0)
    with Image.open(p) as im:
        kinds.append(kind_of(im.width, im.height, im.convert("RGB").tobytes())[0])
path = []
for f, k, t in zip(frames, kinds, times):
    if not path or path[-1][1] != k:
        path.append((f, k, t))
shown = " -> ".join(f"{k} ({f}, {t:.1f} s)" for f, k, t in path)
if "splash" not in kinds:
    sys.exit(f"the boot screen never showed: {shown}")
first = kinds.index("splash")
if times[first] > first_light_max:
    sys.exit(f"the Simurgh first showed at {times[first]:.1f} s, later than {first_light_max:g} s: {shown}")
black = [f for f, k in zip(frames[first:], kinds[first:]) if k == "black"]
if black:
    sys.exit(f"black after the boot screen: {', '.join(black)}; {shown}")
installer = next((i for i in range(first, len(frames)) if kinds[i] not in ("splash", "night", "black")), None)
if installer is None:
    sys.exit(f"the installer was not reached: {shown}")
gaps = [i for i in range(first, installer) if kinds[i] != "splash"]
early = [i for i in gaps if times[installer] - times[i] > handover_max]
if early:
    i = early[0]
    sys.exit(f"the Simurgh left the screen at {frames[i]} ({kinds[i]}, {times[i]:.1f} s), "
             f"{times[installer] - times[i]:.1f} s before the installer ({frames[installer]}); {shown}")
if kinds[-1] in ("splash", "black"):
    sys.exit(f"the installer was not reached (the last frame is {kinds[-1]}): {shown}")
night = times[installer] - times[gaps[0]] if gaps else 0.0
print(f"{len(frames)} frames: the Simurgh from {times[first]:.1f} s to {times[installer - 1]:.1f} s, "
      f"the installer at {times[installer]:.1f} s after {night:.1f} s of night; {shown}")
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
    # keep the firmware's own until the kernel's driver takes it. 64 MiB of
    # video memory: a HiDPI size (2560x1600) does not fit QEMU's 16.
    timeout "$SECONDS_EACH" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars-$size.fd" \
        -cdrom "$ISO" -boot d \
        -vga none -device "VGA,xres=${BASH_REMATCH[1]},yres=${BASH_REMATCH[2]},edid=on,vgamem_mb=64" \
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
