#!/usr/bin/env bash
# The installer refuses, and writes nothing, when it must (ADR 0025
# decision 4), on x86_64 UEFI (QEMU + OVMF). Two scenarios, each a boot of
# the live ISO with refuse-live.sh:
#
#   corrupt-medium  a copy of the ISO with one byte of airootfs.sfs changed
#                   (in the image's padding after the squashfs, so the live
#                   system still starts): the medium check must call it bad
#                   and name the file, the install must be refused.
#   secure-boot-on  OVMF with Secure Boot on: keys made here are enrolled
#                   (PK, KEK, db) and the ISO's kernel is signed with them,
#                   so the firmware really enforces Secure Boot and still
#                   starts the live system. The hardware report must have
#                   its stop line, the install must be refused.
#
# In both, the target disk (random bytes at its start and end, zeros
# between) must be byte-identical afterwards.
#
#   tests/e2e/refuse-x86_64.sh ISO WORK_DIR [SCENARIO...]
#
# Needs qemu-system-x86 qemu-utils ovmf libarchive-tools xorriso
# sbsigntool openssl python3 and virt-fw-vars (pip: tests/e2e/requirements.txt), and
# /dev/kvm for a run of minutes. Never touches a real disk.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
SCENARIOS=("$@")
((${#SCENARIOS[@]})) || SCENARIOS=(corrupt-medium secure-boot-on)
# Each boot's own limit, well under the CI step's 15 minutes for both: a
# boot takes 1 to 2 minutes, so a hang fails here with its log's last lines.
TIMEOUT=${REFUSE_E2E_TIMEOUT:-300}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

code='' sbcode=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${code/CODE/VARS}
for c in /usr/share/OVMF/OVMF_CODE_4M.secboot.fd /usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd; do
    [[ -f $c ]] && { sbcode=$c; break; }
done
label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"

rm -rf -- "$WORK/www" "$WORK/iso"
mkdir -p -- "$WORK/www" "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script refuse "$WORK/www/live.sh"
cat >"$WORK/www/answers" <<'ANS'
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=simurvan-e2e
HOSTNAME=simurvan-refuse
TIMEZONE=UTC
ANS
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

e2e_accel

# The target disk: random bytes where a partition table, a file system
# or a wipe would land, zeros between.
disk=$WORK/disk.raw
new_disk() {
    rm -f -- "$disk"
    truncate -s 30G "$disk"
    head -c 16M /dev/urandom | dd of="$disk" conv=notrunc status=none
    head -c 16M /dev/urandom | dd of="$disk" bs=1M seek=$((30 * 1024 - 16)) conv=notrunc status=none
    sha256sum <"$disk" | cut -d' ' -f1
}

vm() { # vm NAME FIRMWARE_CODE VARS KERNEL MEDIUM [qemu args...]
    local name=$1 fw=$2 fwvars=$3 kernel=$4 medium=$5 shooter rc=0
    local log=$WORK/$name.log sock=$WORK/qmp-$name.sock
    shift 5
    rm -f -- "$sock"
    python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 1 "$log" E2E-GREETER-NEVER x &
    shooter=$!
    timeout "$TIMEOUT" qemu-system-x86_64 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$fw" \
        -drive "if=pflash,format=raw,file=$fwvars" \
        -drive "file=$disk,if=virtio,format=raw" \
        -cdrom "$medium" \
        -kernel "$kernel" \
        -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
        -append "archisobasedir=arch archisolabel=$label $E2E_SCRIPT_ARGS console=ttyS0,115200" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot "$@" || rc=$?
    wait "$shooter" 2>/dev/null || true
    e2e_time_limit "$name" "$rc" "$TIMEOUT" REFUSE_E2E_TIMEOUT "$WORK/host.log"
}

# One byte of airootfs.sfs changed in a copy of the ISO. The squashfs ends
# at its bytes_used (superblock offset 40); the file is padded past it to
# a 4 KiB multiple, and a byte there is read by the medium check only.
corrupt_copy() { # corrupt_copy SRC DST: prints what was changed
    cp -- "$1" "$2"
    local line lba size
    line=$(xorriso -indev "$1" -find /arch/x86_64/airootfs.sfs -exec report_lba -- 2>/dev/null |
        grep "airootfs.sfs") || die "airootfs.sfs not found in the ISO"
    lba=$(awk -F, '{gsub(/[^0-9]/, "", $2); print $2}' <<<"$line")
    size=$(awk -F, '{gsub(/[^0-9]/, "", $4); print $4}' <<<"$line")
    [[ -n $lba && -n $size ]] || die "cannot read where airootfs.sfs is: $line"
    python3 - "$2" "$lba" "$size" <<'PY'
import struct, sys
path, lba, size = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
start = lba * 2048
with open(path, "r+b") as f:
    f.seek(start)
    sb = f.read(96)
    if sb[:4] != b"hsqs":
        sys.exit(f"no squashfs at LBA {lba}")
    used = struct.unpack_from("<Q", sb, 40)[0]
    # In the padding when there is any, else the middle of the image.
    off = size - 1 if size > used else size // 2
    f.seek(start + off)
    b = f.read(1)[0]
    f.seek(start + off)
    f.write(bytes([b ^ 0xFF]))
    where = "padding after the squashfs" if size > used else "middle of the squashfs"
    print(f"airootfs.sfs byte {off} of {size} ({where}): {b:#04x} -> {b ^ 0xFF:#04x}")
PY
}

result=0
for scenario in "${SCENARIOS[@]}"; do
    printf '%s' "$scenario" >"$WORK/www/scenario"
    before=$(new_disk)
    case $scenario in
    corrupt-medium)
        say "corrupt-medium: a copy of the ISO with one byte of airootfs.sfs changed"
        corrupt_copy "$ISO" "$WORK/corrupt.iso"
        cp -- "$vars" "$WORK/vars.fd"
        vm "$scenario" "$code" "$WORK/vars.fd" "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
            "$WORK/corrupt.iso" -machine q35
        rm -f -- "$WORK/corrupt.iso"
        ;;
    secure-boot-on)
        [[ -n $sbcode ]] || die "no Secure Boot OVMF build found (OVMF_CODE_4M.secboot.fd)"
        say "secure-boot-on: test keys enrolled, Secure Boot on, the ISO's kernel signed with them"
        k=$WORK/sbkeys
        rm -rf -- "$k" && mkdir -p -- "$k"
        openssl req -quiet -new -x509 -newkey rsa:2048 -nodes -days 1 -sha256 \
            -subj "/CN=Simurvan E2E test key (not a release key)/" \
            -keyout "$k/test.key" -out "$k/test.crt" 2>/dev/null
        sbsign --key "$k/test.key" --cert "$k/test.crt" \
            --output "$k/vmlinuz-signed" "$WORK/iso/arch/boot/x86_64/vmlinuz-linux"
        g=5e1f0a2b-7c3d-4e8f-9a01-23456789abcd
        virt-fw-vars -i "$vars" -o "$WORK/vars-sb.fd" \
            --set-pk "$g" "$k/test.crt" --add-kek "$g" "$k/test.crt" --add-db "$g" "$k/test.crt" \
            --no-microsoft --sb
        vm "$scenario" "$sbcode" "$WORK/vars-sb.fd" "$k/vmlinuz-signed" "$ISO" \
            -machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on
        ;;
    *) die "unknown scenario $scenario" ;;
    esac
    log=$WORK/$scenario.log
    grep -a 'REFUSE-E2E' "$log" || true
    # The ISO's own script= fetcher (iso/profile/airootfs/root/
    # .automated_script.sh) logs to the serial console: proof it is the
    # one on the ISO, and any failed try is in the log above.
    if grep -aq 'simurvan script=: running http://10.0.2.2:8000/live.sh' "$log"; then
        echo "E2E: PASS $scenario: the ISO fetched and ran script= with its own logged fetcher ($(grep -ac 'simurvan script=: try ' "$log") failed tries)" | tee -a "$WORK/host.log"
    else
        echo "E2E: FAIL $scenario: no 'simurvan script=: running' line: $(grep -a 'simurvan script=' "$log" | tr -d '\r' | tail -n 5 | tr '\n' ' ')" | tee -a "$WORK/host.log"
        result=1
    fi
    after=$(sha256sum <"$disk" | cut -d' ' -f1)
    if [[ $before == "$after" ]]; then
        echo "E2E: PASS $scenario: the target disk is byte-identical ($after)" | tee -a "$WORK/host.log"
    else
        echo "E2E: FAIL $scenario: the target disk changed ($before -> $after)" | tee -a "$WORK/host.log"
        result=1
    fi
    if ! grep -aq 'REFUSE-E2E: REFUSE-DONE' "$log"; then
        echo "E2E: FAIL $scenario: the live system did not finish its checks" | tee -a "$WORK/host.log"
        result=1
        printf '\n----- last lines of %s -----\n' "$log"
        tail -n 120 -- "$log" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    elif grep -aq 'REFUSE-E2E: FAIL' "$log"; then
        echo "E2E: FAIL $scenario: a check on the live system failed" | tee -a "$WORK/host.log"
        result=1
    else
        echo "E2E: PASS $scenario: refused, as ADR 0025 says" | tee -a "$WORK/host.log"
    fi
done
rm -f -- "$disk"
((result == 0)) || exit 1
say "refusals: PASS"
