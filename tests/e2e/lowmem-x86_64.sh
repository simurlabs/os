#!/usr/bin/env bash
# The live ISO starts on a machine with little memory (ADR 0035). Firmware
# with a fragmented memory map cannot hand the boot loader one large block
# for the initramfs; the loader then starts the kernel without it, and the
# person sees a panic that looks like a bad stick. Low memory under OVMF is
# a repeatable stand-in for that, independent of any one firmware.
#
# For each size, an x86_64 UEFI VM (QEMU + OVMF) with that much memory
# boots a copy of the ISO as a CD through its own Limine, with the Simurvan
# entry's own options and only script= added (no serial console, so the
# screen is the one a person sees, Plymouth included). The live script
# (lowmem-live.sh) records the boot's times, shows the installer's first
# screen and asks for an unattended install. A size passes when:
#
#   * the installer answered on its event stream (virtio-serial, ADR 0027)
#     with a refusal that names the memory: the live system came up whole
#     and the installer ran and judged this machine;
#   * a screen showed Simurvan's boot screen (check_splash.py).
#
#   tests/e2e/lowmem-x86_64.sh ISO WORK_DIR [MIB...]   (default: 512)
#
# Needs qemu-system-x86 ovmf mtools fdisk python3; /dev/kvm for speed.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
SIZES=("$@")
((${#SIZES[@]})) || SIZES=(512)
# Each boot's own limit. A boot ends in about 90 s (the installer answers
# 41 to 46 s after power-on, ADR 0035); three of them at this limit still
# end inside the CI step's 15 minutes, so a hang fails here, named.
TIMEOUT=${LOWMEM_E2E_TIMEOUT:-240}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")
say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
# shellcheck source=tests/e2e/iso-esp.sh
source "$HERE/iso-esp.sh"
export MTOOLS_SKIP_CHECK=1

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
e2e_accel

rm -rf -- "$WORK/www" && mkdir -p -- "$WORK/www"
e2e_live_script lowmem "$WORK/www/live.sh"
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

# One copy of the ISO with script= in its Simurvan entry: Limine, the
# kernel and the initramfs are the ISO's own, loaded by the firmware.
cp -- "$ISO" "$WORK/lowmem.iso"
esp_add_options "$WORK/lowmem.iso" "$E2E_SCRIPT_ARGS" ||
    die "cannot prepare the ISO's entry"

# refused EVENTS: the installer's refusal naming the memory, as JSON.
refused() {
    python3 - "$1" <<'PY'
import json, sys
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    line = line.strip().strip("\x00")
    if not line:
        continue
    try:
        ev = json.loads(line)
    except json.JSONDecodeError:
        continue
    if ev.get("event") == "refused" and "memory" in ev.get("detail", ""):
        print(ev["detail"])
        sys.exit(0)
sys.exit(1)
PY
}

boot() { # boot MIB
    local mib=$1 name=lowmem-$1
    local log=$WORK/$name.log events=$WORK/$name-events.jsonl sock=$WORK/qmp-$name.sock
    local shots=$WORK/shots/$name shooter qemu answered=''
    rm -rf -- "$shots" && mkdir -p -- "$shots"
    rm -f -- "$sock" "$events"
    : >"$log"
    cp -- "${code/CODE/VARS}" "$WORK/vars-$name.fd"
    python3 "$HERE/qmp_shots.py" "$sock" "$shots" "$name" 1 "$log" &
    shooter=$!
    local t0=$SECONDS
    timeout "$TIMEOUT" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m "$mib" \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars-$name.fd" \
        -cdrom "$WORK/lowmem.iso" -boot d \
        -device virtio-serial-pci -chardev "file,id=ev,path=$events" \
        -device virtserialport,chardev=ev,name=org.simurvan.install.0 \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot &
    qemu=$!
    while kill -0 "$qemu" 2>/dev/null; do
        if [[ -z $answered && -s $events ]] && refused "$events" >/dev/null; then
            answered=$((SECONDS - t0))
        fi
        grep -aq 'LOWMEM-E2E: DONE' "$log" && break
        sleep 1
    done
    local rc=0
    if kill -0 "$qemu" 2>/dev/null; then
        # DONE is in the log: the guest powers off by itself; whatever is
        # left after 3 s is stopped.
        sleep 3
        kill "$qemu" 2>/dev/null || true
        wait "$qemu" 2>/dev/null || true
    else
        wait "$qemu" 2>/dev/null || rc=$?
    fi
    e2e_time_limit "$name" "$rc" "$TIMEOUT" LOWMEM_E2E_TIMEOUT
    wait "$shooter" 2>/dev/null || true
    grep -a 'LOWMEM-E2E: ' "$log" | tr -d '\r' | sed "s/^/  [$mib MiB] /" || true
    local ok=1 why
    if why=$(refused "$events" 2>/dev/null); then
        say "PASS $mib MiB: the installer answered on its event stream ${answered:-?} s after power-on: refused, $why"
    else
        say "FAIL $mib MiB: no refusal naming the memory on the installer's event stream (screens in $shots)"
        ok=0
    fi
    if why=$(python3 "$HERE/check_splash.py" "$shots"/*.png); then
        say "PASS $mib MiB: Simurvan's boot screen showed ($why)"
    else
        say "FAIL $mib MiB: Simurvan's boot screen never showed: $why"
        ok=0
    fi
    ((ok))
}

failed=()
for mib in "${SIZES[@]}"; do
    [[ $mib =~ ^[0-9]+$ ]] || die "not a size in MiB: $mib"
    say "booting the live ISO with $mib MiB of memory (serial log: $WORK/lowmem-$mib.log)"
    boot "$mib" || failed+=("$mib")
done
rm -f -- "$WORK/lowmem.iso"
((${#failed[@]} == 0)) || die "failed with: ${failed[*]} MiB"
say "PASS the live ISO reaches its installer with ${SIZES[*]} MiB"
