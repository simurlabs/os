#!/usr/bin/env bash
# End-to-end test of moving a systemd-boot install to Limine and back
# (ADR 0021, amendment of 2026-12-01) on x86_64 UEFI (QEMU + OVMF), through
# the real chain: firmware -> systemd-boot or Limine -> kernel. The ISO
# installs Simurvan unattended; migrate-live.sh then makes it a systemd-boot
# install with no Limine, as machines installed before 2026-11-30 are.
# migrate-guest.sh does the rest over six boots: a move whose trial boot
# panics (and is undone by itself), a move that is kept, and the way back.
#
#   tests/e2e/migrate-x86_64.sh ISO WORK_DIR
#
# Needs qemu-system-x86 ovmf libarchive-tools util-linux python3, and
# /dev/kvm for a run of minutes. The VM's disk is a file in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
TIMEOUT=${MIGRATE_E2E_TIMEOUT:-1200}
BOOT_TIMEOUT=${MIGRATE_E2E_BOOT_TIMEOUT:-600}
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

rm -rf -- "$WORK/www" "$WORK/iso"
mkdir -p -- "$WORK/www" "$WORK/iso"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script migrate "$WORK/www/live.sh"
install -m755 "$HERE/migrate-guest.sh" "$WORK/www/migrate-guest.sh"
install -m644 "$HERE/migrate-e2e.service" "$WORK/www/migrate-e2e.service"
cat >"$WORK/www/answers" <<'ANS'
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=simurvan-e2e
HOSTNAME=simurvan-migrate
TIMEZONE=UTC
ANS
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

disk=$WORK/disk.qcow2
rm -f -- "$disk"
qemu-img create -q -f qcow2 "$disk" 30G
cp -- "$vars" "$WORK/vars.fd"
e2e_accel
vm() { # vm <name> <limit> [qemu args...]: serial log $WORK/<name>.log
    local name=$1 limit=$2 rc=0 var=MIGRATE_E2E_BOOT_TIMEOUT
    shift 2
    [[ $name == install ]] && var=MIGRATE_E2E_TIMEOUT
    timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
        -drive "file=$disk,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$WORK/$name.log" -no-reboot "$@" || rc=$?
    e2e_time_limit "$name" "$rc" "$limit" "$var"
}

say "installing, then turning it into a systemd-boot install (serial log: $WORK/install.log)"
vm install "$TIMEOUT" -cdrom "$ISO" \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label $E2E_SCRIPT_ARGS console=ttyS0,115200"
grep -a 'MIGRATE-E2E' "$WORK/install.log" || true
grep -aq 'MIGRATE-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
! grep -aq 'MIGRATE-E2E: FAIL' "$WORK/install.log" || die "a step on the live ISO failed"

# Boot 2 is the trial whose initramfs cannot boot: it must panic and reset
# by itself (panic=10; -no-reboot ends QEMU) well inside a short limit.
for n in $(seq 1 6); do
    say "boot $n from the disk (serial log: $WORK/boot$n.log)"
    if ((n > 1)) && grep -aq 'E2E-NEXT-BOOT-FAILS' "$WORK/boot$((n - 1)).log"; then
        t0=$SECONDS
        vm "boot$n" 300
        if grep -aq 'E2E: ' "$WORK/boot$n.log" || ((SECONDS - t0 >= 290)); then
            echo "E2E: FAIL boot $n should have failed by itself and did not ($((SECONDS - t0)) s)" | tee -a "$WORK/host.log"
            break
        fi
        if grep -aq 'Kernel panic' "$WORK/boot$n.log"; then
            echo "E2E: PASS boot $n: the trial through Limine panicked and reset by itself in $((SECONDS - t0)) s" | tee -a "$WORK/host.log"
        else
            echo "E2E: PASS boot $n ended by itself in $((SECONDS - t0)) s (no panic line on the serial console)" | tee -a "$WORK/host.log"
        fi
        continue
    fi
    vm "boot$n" "$BOOT_TIMEOUT"
    grep -aq 'E2E-RESULT' "$WORK/boot$n.log" && break
    grep -aq "E2E-STAGE-DONE $n" "$WORK/boot$n.log" || { say "boot $n did not finish its stage"; break; }
done

grep -ah 'E2E: ' "$WORK"/install.log "$WORK"/boot*.log "$WORK/host.log" 2>/dev/null | sed 's/^.*E2E: /E2E: /' || true
if ! grep -aq 'E2E-RESULT PASS' "$WORK"/boot*.log || grep -aq 'E2E: FAIL' "$WORK/host.log" 2>/dev/null; then
    for f in "$WORK"/install.log "$WORK"/boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 100 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    exit 1
fi
say "systemd-boot to Limine and back: PASS"
