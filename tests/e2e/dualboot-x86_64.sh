#!/usr/bin/env bash
# End-to-end test of dual boot and disk encryption (ADR 0023, 0024) on
# x86_64 UEFI (QEMU + OVMF). A disk is laid out like a Windows laptop after
# Windows was shrunk: an EFI system partition holding "Windows Boot
# Manager" (a stand-in: the UEFI shell, whose startup.nsh prints a marker
# and powers off), the MSR, an NTFS partition, a recovery partition at the
# end, and free space between. The ISO installs Simurvan into the free
# space, encrypted (unattended, INSTALL=free ENCRYPT=yes); dual-guest.sh
# then checks the installed system over two boots (the passphrase typed at
# Simurvan's boot screen each time), and a third boot chainloads Windows
# from Limine's menu. Windows' four partitions and the BitLocker fixture must be byte-identical
# before and after.
#
#   tests/e2e/dualboot-x86_64.sh ISO WINDOWS_STANDIN_EFI WORK_DIR [CANARY_POOL]
#
# With CANARY_POOL (tests/e2e/make_packages.py --no-qs) boot 1 also runs
# two updates inside the encrypted root: one the health check must undo,
# one it keeps.
#
# Needs qemu-system-x86 ovmf libarchive-tools gdisk dosfstools ntfs-3g
# python3, sudo (loop devices) and /dev/kvm for a run of minutes. Never
# touches a real disk: the VM's disk is a file in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
# shellcheck source=tests/e2e/handoff-lib.sh
source "$HERE/handoff-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
STANDIN=$(realpath -- "${2:?Windows stand-in EFI binary}")
WORK=${3:?work dir}
POOL=${4:-}
[[ -z $POOL ]] || POOL=$(realpath -- "$POOL")
TIMEOUT=${DUAL_E2E_TIMEOUT:-1200}  # the install, about 3 min with KVM
# A boot from the disk takes about a minute: a stuck one ends here rather
# than at the install's limit.
BOOT_TIMEOUT=${DUAL_E2E_BOOT_TIMEOUT:-600}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")
# The passphrase, also the user's password: typed at the boot screen every
# 15 s from 40 s on (Limine's 5 s menu is long gone by then, so no key
# reaches its editor) until the guest's first line reaches the serial log.
SECRET=simurvan-e2e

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

# --- The Windows-like disk -------------------------------------------------
disk=$WORK/disk.raw
rm -f -- "$disk"
# 30 GiB: the free space left is just over the installer's 20 GiB minimum
# (the small-disk case of the installer comparison, gap 13).
truncate -s 30G "$disk"
# Partition 7, next to Windows, carries a BitLocker signature (gap 5): the
# plan must name it. Numbered 7 so Simurvan's still take 5 and 6.
sgdisk -o \
    -n 1:2048:+100M -t 1:ef00 -c 1:"EFI system partition" \
    -n 2:0:+16M -t 2:0c01 -c 2:"Microsoft reserved partition" \
    -n 3:0:+8G -t 3:0700 -c 3:"Basic data partition" \
    -n 7:0:+32M -t 7:0700 -c 7:"BitLocker fixture" \
    -n 4:-600M:0 -t 4:2700 -c 4:"Recovery" "$disk" >/dev/null
sgdisk -p "$disk"
loop=$(sudo losetup -f --show -P "$disk")
release() { sudo umount "$WORK/esp" 2>/dev/null || true; sudo losetup -d "$loop" 2>/dev/null || true; }
trap release EXIT
sudo mkfs.fat -F 32 -n SYSTEM "${loop}p1" >/dev/null
sudo mkfs.ntfs -Q -q -L Windows "${loop}p3"
sudo mkfs.ntfs -Q -q -L Recovery "${loop}p4"
# BitLocker's boot sector (-FVE-FS-) and its three metadata blocks, as
# libblkid checks them: lsblk then calls the partition BitLocker.
python3 - "$WORK/bitlocker.img" <<'PY'
import struct, sys
img = bytearray(32 << 20)
bs = memoryview(img)[:512]
bs[0:3] = b"\xeb\x58\x90"
bs[3:11] = b"-FVE-FS-"
struct.pack_into("<H", img, 11, 512)
img[13] = 8
offs = (0x100000, 0x200000, 0x300000)
struct.pack_into("<3Q", img, 176, *offs)
img[510:512] = b"\x55\xaa"
for o in offs:
    img[o:o + 8] = b"-FVE-FS-"
    struct.pack_into("<HH", img, o + 8, 64, 2)
open(sys.argv[1], "wb").write(img)
PY
sudo dd if="$WORK/bitlocker.img" of="${loop}p7" bs=1M conv=fsync status=none
[[ $(sudo blkid -p -o value -s TYPE "${loop}p7") == BitLocker ]] || die "the BitLocker fixture is not seen as BitLocker"
mkdir -p "$WORK/esp"
sudo mount "${loop}p1" "$WORK/esp"
sudo install -D -m644 "$STANDIN" "$WORK/esp/EFI/Microsoft/Boot/bootmgfw.efi"
# The UEFI shell runs startup.nsh from its own directory first, then from
# its search path: one copy beside it, one at the partition's root.
for nsh in "$WORK/esp/EFI/Microsoft/Boot/startup.nsh" "$WORK/esp/startup.nsh"; do
    printf 'echo WINDOWS-STANDIN-BOOTED\r\nreset -s\r\n' | sudo tee "$nsh" >/dev/null
done
sudo umount "$WORK/esp"
windows_sums() { sudo sha256sum "${loop}p1" "${loop}p2" "${loop}p3" "${loop}p4" "${loop}p7" | awk '{print $1}'; }
windows_sums >"$WORK/windows-before.sha256"
sudo losetup -d "$loop"
trap - EXIT
say "Windows-like disk ready: ESP, MSR, NTFS, recovery; free space between"

# --- Served to the live ISO ------------------------------------------------
rm -rf -- "$WORK/www" "$WORK/iso"
mkdir -p -- "$WORK/www" "$WORK/iso"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script dual "$WORK/www/live.sh"
install -m755 "$HERE/dual-guest.sh" "$WORK/www/dual-guest.sh"
# The hops of the boot screen's frame handed on (dual-guest.sh, ADR 0041).
install -m644 "$HERE/handoff-lib.sh" "$WORK/www/handoff-lib.sh"
install -m644 "$HERE/dual-e2e.service" "$WORK/www/dual-e2e.service"
mkdir -p -- "$WORK/www/pool"
if [[ -n $POOL ]]; then
    for v in 1 4 7; do cp -- "$POOL/e2e-canary-$v-1-any.pkg.tar.gz" "$WORK/www/pool/"; done
fi
(cd "$WORK/www/pool" && ls -1 >../pool.list)
cat >"$WORK/www/dual-answers" <<ANS
DISK=/dev/vda
INSTALL=free
ENCRYPT=yes
PASSPHRASE=$SECRET
FULLNAME=Saman Shirdel
USERNAME=saman
PASSWORD=$SECRET
HOSTNAME=simurvan-dual
TIMEZONE=Asia/Tehran
KEYMAP=ru
ERASE=/dev/vda
ANS
e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"
cp -- "$vars" "$WORK/vars.fd"

e2e_accel
mkdir -p -- "$WORK/shots"
vm() { # vm <name> [qemu args...]: serial log $WORK/<name>.log
    local name=$1 shooter limit=$TIMEOUT var=DUAL_E2E_TIMEOUT rc=0
    [[ $name == boot* ]] && limit=$BOOT_TIMEOUT var=DUAL_E2E_BOOT_TIMEOUT
    local log=$WORK/$name.log sock=$WORK/qmp-$name.sock
    shift
    rm -f -- "$sock"
    # When the guest says its login screen is up, the password is typed
    # there too (dual-guest.sh checks the desktop starts).
    # The first boot from the disk is also watched closely from the boot
    # screen (and its passphrase prompt) to the login screen (ADR 0040),
    # and on, through the password, to the desktop (ADR 0041).
    local watch=''
    [[ $name == boot1 ]] && watch=$WORK/handoff.tsv
    QMP_WATCH=$watch QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=2 QMP_WATCH_LIMIT=180 python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 1 "$log" E2E-GREETER-READY "$SECRET" &
    shooter=$!
    # 2 GiB of RAM: the low-memory case (installer comparison, gap 13).
    # The keyboard is virtio only on the disk's boots (ADR 0033): no PS/2,
    # so the passphrase reaches the boot screen only if the initramfs has
    # virtio_input, which mkinitcpio's keyboard hook does not add. The
    # install sees the same virtio keyboard, from which it takes the modules.
    timeout "$limit" qemu-system-x86_64 -machine "q35${VM_NO_PS2:+,i8042=off}" "${accel[@]}" -smp 2 -m 2048 \
        -device virtio-keyboard-pci \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars.fd" \
        -drive "file=$disk,if=virtio,format=raw,discard=unmap" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot "$@" || rc=$?
    wait "$shooter" 2>/dev/null || true
    e2e_time_limit "$name" "$rc" "$limit" "$var" "$WORK/host.log"
}

say "installing into the free space, encrypted (serial log: $WORK/install.log)"
# The ISO on a slow USB 2 stick (gap 13): a USB mass-storage device behind
# an EHCI controller, reads throttled to 30 MB/s like a cheap stick. The
# medium check, the live system and the image all come from it.
vm install -device usb-ehci,id=ehci \
    -drive "if=none,id=stick,file=$ISO,format=raw,readonly=on,throttling.bps-read=31457280" \
    -device usb-storage,bus=ehci.0,drive=stick,removable=on \
    -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
    -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
    -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
grep -a 'DUAL-E2E' "$WORK/install.log" || true
grep -aq 'DUAL-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
! grep -aq 'DUAL-E2E: FAIL' "$WORK/install.log" || die "a check on the live ISO failed"
# Where the encrypted install's time went (ADR 0039): the steps' seconds on
# the installer's ok lines, the commands inside them from its log.
grep -aE '^ ok \[[0-9]+/12\]| ok the install.s steps took' "$WORK/install.log" | tr -d '\r' || true
python3 "$HERE/install_timeline.py" /nonexistent "$WORK/install.log" "$WORK" || true
# ADR 0051: the slow end's budget (2 vCPUs, 2 GiB, a USB 2 stick,
# encrypted), judged at the end with the rest; never without KVM.
budget_rc=0
python3 "$HERE/../ci/install_budget.py" check dualboot "$WORK/install.log" "$WORK" || budget_rc=$?
if ((budget_rc)) && [[ ${accel[1]} != kvm ]]; then
    say "the install budget is not judged without KVM (exit $budget_rc kept as a measure)"
    budget_rc=0
fi
if ((budget_rc)); then
    echo "E2E: FAIL the install's time (install-times.tsv; tests/ci/install_budget.py exit $budget_rc, ADR 0051)" >>"$WORK/host.log"
fi

stages_ok=1
for n in 1 2; do
    say "boot $n from the disk: the passphrase at Simurvan's boot screen (serial log: $WORK/boot$n.log)"
    # Russian keyboard (KEYMAP above, ADR 0030): the passphrase is Latin and
    # typed with US English keys, so the disk opens only if the boot screen
    # reads Latin letters with the Russian keymap, and the login screen
    # only if its first layout is Latin.
    QMP_LAYOUT=us QMP_TYPE_TEXT=$SECRET QMP_TYPE_START=40 QMP_TYPE_EVERY=15 QMP_TYPE_STOP="dual-boot stage" VM_NO_PS2=1 vm "boot$n"
    grep -aq "E2E-STAGE-DONE $n" "$WORK/boot$n.log" || { say "boot $n did not finish its stage"; stages_ok=0; break; }
    grep -aq 'E2E: FAIL' "$WORK/boot$n.log" && { say "boot $n: a check failed"; stages_ok=0; break; }
done

# ADR 0040: boot 1, from the boot screen (the passphrase asked on it) to
# the login screen, a screen every 0.1 s: never a black one.
if [[ ! -s $WORK/handoff.tsv ]]; then
    echo "E2E: FAIL boot 1 was not watched from the boot screen to the login screen (no handoff.tsv)" | tee -a "$WORK/host.log"
elif verdict=$(python3 "$HERE/check_handoff.py" "$WORK/handoff.tsv"); then
    echo "E2E: PASS boot 1 went from the boot screen, through the passphrase, to the login screen without a black frame: $verdict" | tee -a "$WORK/host.log"
else
    echo "E2E: FAIL boot 1, from the boot screen to the login screen: $verdict (handoff.tsv, shots/boot1-handoff-*.png)" | tee -a "$WORK/host.log"
fi
# ADR 0041: from the boot screen to the desktop, never a console frame; a
# measurement until the guest says every hop is built (ADR 0048).
if verdict=$(e2e_handoff_verdict "$WORK/handoff.tsv" "$WORK/boot1.log"); then
    echo "E2E: $verdict" | tee -a "$WORK/host.log"
else
    echo "E2E: $verdict (handoff.tsv, shots/boot1-handoff-*.png)" | tee -a "$WORK/host.log"
fi

# Windows' partitions, untouched by the install, two boots and a rollback.
loop=$(sudo losetup -f --show -P -r "$disk")
windows_sums >"$WORK/windows-after.sha256"
sudo losetup -d "$loop"
if cmp -s "$WORK/windows-before.sha256" "$WORK/windows-after.sha256"; then
    echo "E2E: PASS Windows' four partitions and the BitLocker one are byte-identical after the install and two boots" | tee -a "$WORK/host.log"
else
    echo "E2E: FAIL Windows' partitions changed" | tee -a "$WORK/host.log"
    diff "$WORK/windows-before.sha256" "$WORK/windows-after.sha256" || true
fi

if ((stages_ok)); then
    say "boot 3: Limine boots Windows once (serial log: $WORK/boot3.log)"
    vm boot3
else
    say "boot 3 skipped: the one-shot for Windows was not set"
fi
if grep -aq 'WINDOWS-STANDIN-BOOTED' "$WORK/boot3.log"; then
    echo "E2E: PASS Limine chainloaded Windows Boot Manager from Windows' own partition" | tee -a "$WORK/host.log"
else
    echo "E2E: FAIL Windows did not boot from Limine's menu" | tee -a "$WORK/host.log"
fi

grep -ah 'E2E: ' "$WORK"/install.log "$WORK"/boot*.log "$WORK/host.log" | sed 's/^.*E2E: /E2E: /' || true
if ! grep -aq 'E2E-RESULT PASS' "$WORK"/boot*.log || grep -aq 'E2E: FAIL' "$WORK/host.log"; then
    for f in "$WORK"/install.log "$WORK"/boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 100 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    exit 1
fi
say "dual boot and encryption: PASS"
