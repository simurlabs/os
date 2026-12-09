#!/usr/bin/env bash
# The hardware harness (ADR 0068 decision 7): a QEMU VM (q35, OVMF) that
# claims one real machine's identity, installed from the ISO and booted
# once from its disk, held to what Simurvan must decide on that machine.
#
#   tests/e2e/hardware-x86_64.sh MACHINE ISO WORK_DIR
#
# MACHINE is a name from tests/e2e/hardware/machines/ (machine.py list) or
# a path to such a file. What the VM claims, and how each claim reaches the
# guest, is machine.py's: DMI by -smbios, the CPU by -cpu's properties, PCI
# functions by vfio-user-pci devices served by fakepci.py (no device
# behind them), ACPI ids and a battery by an extra SSDT (compiled here with
# iasl). The harness VM's own functions sit at fixed slots, so the guest's
# addresses are the machine file's: VGA 01.0, the network card 02.0 (the
# install only), the disk 03.0, the facts port 04.0.
#
#   1. the live ISO (hardware-live.sh) reads the machine, sends what it read
#      on the port, and installs unattended; its plan is made from that
#      reading
#   2. the installed system boots once with no network card
#      (hardware-guest.sh), so a row left for the first boot with a network
#      keeps waiting; it sends its record, plan, packages, units, doctor
#      and the desktop's notice on the port and powers off
#   3. check.py holds both to the machine file; WORK_DIR/result.txt is its
#      verdict. A `claim` failure is the harness's (the VM was not the
#      machine), a `plan` failure is Simurvan's.
#
# It never asserts that a driver drives a device: no device is behind a
# claimed id. Under KVM the CPU's identity is claimed (CPUID), not its
# silicon. Needs qemu-system-x86 (10.1 or later, for vfio-user-pci),
# qemu-utils, ovmf, libarchive-tools, acpica-tools (iasl), python3, and
# /dev/kvm for a run of minutes. QEMU names another qemu-system-x86_64;
# HW_E2E_TIMEOUT and HW_E2E_BOOT_TIMEOUT bound the install and the boot.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
HW=$HERE/hardware
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
TIMEOUT=${HW_E2E_TIMEOUT:-1200}
BOOT_TIMEOUT=${HW_E2E_BOOT_TIMEOUT:-600}
QEMU=${QEMU:-qemu-system-x86_64}

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

(($# == 3)) || die "usage: $0 MACHINE ISO WORK_DIR"
MACHINE=$1
[[ $MACHINE == */* || $MACHINE == *.toml ]] || MACHINE=$HW/machines/$MACHINE.toml
[[ -f $MACHINE ]] || die "no machine file $MACHINE (machine.py list $HW/machines names them)"
MACHINE=$(realpath -- "$MACHINE")
ISO=$(realpath -- "$2")
WORK=$3
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")
python3 "$HW/machine.py" check "$MACHINE" >/dev/null || die "$MACHINE is not a valid machine file"
name=$(basename -- "$MACHINE" .toml)

# The device list is read whole before it is searched: `QEMU | grep -q`
# under pipefail fails when grep stops at the name while QEMU still writes
# (SIGPIPE, status 141), and a QEMU that has the device is refused.
devices=$("$QEMU" -device help 2>/dev/null) || devices=''
grep -qF '"vfio-user-pci"' <<<"$devices" ||
    die "$("$QEMU" --version | head -n1) has no vfio-user-pci device (QEMU 10.1 or later has it)"
# OVMF_CODE (and OVMF_VARS) name the firmware where the usual paths do not.
code=${OVMF_CODE:-}
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -z $code && -f $c ]] && code=$c
done
[[ -n $code && -f $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${OVMF_VARS:-${code/CODE/VARS}}
label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"

rm -rf -- "$WORK/www" "$WORK/iso" "$WORK/s" "$WORK/results"
mkdir -p -- "$WORK/www" "$WORK/iso" "$WORK/s" "$WORK/results"
rm -f -- "$WORK"/*.log "$WORK"/*.tar "$WORK/result.txt"

# The extra ACPI table, when the machine claims ACPI ids or a battery.
aml=''
if [[ -n $(python3 "$HW/machine.py" ssdt "$MACHINE") ]]; then
    command -v iasl >/dev/null || die "the machine claims ACPI ids or a battery: install acpica-tools (iasl)"
    python3 "$HW/machine.py" ssdt "$MACHINE" >"$WORK/ssdt.asl"
    iasl -p "$WORK/ssdt" "$WORK/ssdt.asl" >"$WORK/iasl.log" 2>&1 || die "iasl: $(cat "$WORK/iasl.log")"
    aml=$WORK/ssdt.aml
fi

bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script hardware "$WORK/www/live.sh"
install -m755 "$HERE/hardware-guest.sh" "$WORK/www/hardware-guest.sh"
install -m644 "$HERE/hardware-e2e.service" "$WORK/www/hardware-e2e.service"
install -m644 "$HW/facts.sh" "$WORK/www/facts.sh"
install -m755 "$HW/notify-send.sh" "$WORK/www/notify-send.sh"
cat >"$WORK/www/answers" <<'ANS'
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=simurvan-e2e
HOSTNAME=simurvan-hardware
TIMEZONE=UTC
ANS
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

# The claimed PCI functions, served for the install and the boot alike.
fake_pid=''
python3 "$HW/fakepci.py" "$MACHINE" "$WORK/s" >"$WORK/fakepci.log" 2>&1 &
fake_pid=$!
trap 'kill "$E2E_HTTP_PID" "$fake_pid" 2>/dev/null || true' EXIT
for _ in $(seq 1 100); do
    [[ -f $WORK/s/ready ]] && break
    kill -0 "$fake_pid" 2>/dev/null || die "fakepci.py stopped: $(cat "$WORK/fakepci.log")"
    sleep 0.1
done
[[ -f $WORK/s/ready ]] || die "fakepci.py did not get ready: $(cat "$WORK/fakepci.log")"

mapfile -t claim < <(python3 "$HW/machine.py" qemu-args "$MACHINE" "$WORK/s" "$aml")
cpu_claim=$(python3 "$HW/machine.py" cpu "$MACHINE")
e2e_accel
# accel is (-accel KIND -cpu MODEL): the claimed identity goes after MODEL.
accel[3]+=$cpu_claim
say "$name: $(python3 "$HW/machine.py" check "$MACHINE" | sed 's/^ok [^:]*: //')"
say "the VM's CPU: -cpu ${accel[3]}"

disk=$WORK/disk.qcow2
rm -f -- "$disk"
qemu-img create -q -f qcow2 "$disk" 30G
cp -- "$vars" "$WORK/vars.fd"
vm() { # vm <name> <limit> <facts tar> [qemu args...]: serial log $WORK/<name>.log
    local run=$1 limit=$2 tar=$3 rc=0 var=HW_E2E_BOOT_TIMEOUT
    shift 3
    [[ $run == install ]] && var=HW_E2E_TIMEOUT
    timeout "$limit" "$QEMU" -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
        -vga std \
        -drive "file=$disk,if=none,id=disk0,format=qcow2" -device virtio-blk-pci,drive=disk0,addr=03.0 \
        -device virtio-serial-pci,id=facts,addr=04.0 \
        -chardev "file,id=factsout,path=$tar" -device virtserialport,bus=facts.0,chardev=factsout,name=org.simurvan.hardware.0 \
        "${claim[@]}" \
        -display none -serial "file:$WORK/$run.log" -no-reboot "$@" || rc=$?
    e2e_time_limit "$run" "$rc" "$limit" "$var" "$WORK/host.log"
    return 0
}

say "$name: the live ISO reads it and installs (serial log: $WORK/install.log)"
vm install "$TIMEOUT" "$WORK/live.tar" -cdrom "$ISO" \
    -netdev user,id=n0 -device virtio-net-pci,netdev=n0,addr=02.0,romfile= \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
grep -a 'HW-E2E' "$WORK/install.log" || true

# What came back. No facts from the live system means the VM never came up
# as this machine: the harness's failure (a claim), not Simurvan's.
fail_claim() {
    printf 'FAIL claim: %s\n%s: FAIL (the VM was not the machine it claims; the harness, not Simurvan, is wrong here)\n' \
        "$1" "$name" | tee "$WORK/result.txt"
    tail_logs
    exit 1
}
tail_logs() {
    local f
    for f in "$WORK"/install.log "$WORK"/boot.log "$WORK"/fakepci.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 100 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
}
if [[ ! -s $WORK/live.tar ]] || ! tar -xf "$WORK/live.tar" -C "$WORK/results"; then
    fail_claim "the live system sent no facts: the VM did not boot as $name (-cpu ${accel[3]}; install.log)"
fi
if ! grep -aq 'HW-E2E: INSTALL-DONE' "$WORK/install.log" || grep -aq 'HW-E2E: FAIL' "$WORK/install.log"; then
    python3 "$HW/check.py" "$MACHINE" "$WORK/results" | tee "$WORK/result.txt" || true
    printf '%s: FAIL the install on the live ISO (install.log)\n' "$name" | tee -a "$WORK/result.txt"
    tail_logs
    exit 1
fi

say "$name: the installed system's first boot, with no network card (serial log: $WORK/boot.log)"
vm boot "$BOOT_TIMEOUT" "$WORK/installed.tar" -nic none
grep -a 'HW-E2E' "$WORK/boot.log" || true
if [[ -s $WORK/installed.tar ]]; then
    tar -xf "$WORK/installed.tar" -C "$WORK/results" || printf 'the installed system'"'"'s facts are not a whole tar\n'
fi

rc=0
python3 "$HW/check.py" "$MACHINE" "$WORK/results" | tee "$WORK/result.txt" || rc=$?
if ((rc != 0)); then
    tail_logs
    exit 1
fi
say "$name: PASS"
