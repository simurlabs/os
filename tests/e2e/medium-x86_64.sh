#!/usr/bin/env bash
# The live ISO starts however it was put on a USB stick (2026-12-01,
# Saman's laptop: a Ventoy stick dropped to archiso's rescue shell, "the
# medium was not found"). Each scenario makes a stick, attaches it to an
# x86_64 UEFI VM (QEMU + OVMF) as a USB mass-storage device, and boots:
#
#   ventoy     Ventoy (pinned release) installed on the stick, the ISO copied
#              onto its exFAT partition as a file; the VM boots the stick's
#              firmware entry, picks the ISO in Ventoy's menu and its normal
#              mode (Enter, Enter), and Ventoy starts the ISO's own Limine.
#   iso-file   a plain exFAT stick with the ISO as a file in a folder (other
#              multiboot makers); the ISO's own kernel, initramfs and Limine
#              options are started directly, with the console on serial too,
#              so the initramfs's messages land in WORK/iso-file.log.
#   files      the ISO's files copied onto a FAT32 stick (Rufus' ISO mode);
#              the firmware starts the copied Limine.
#   image      the ISO written as an image (dd, Etcher, Rufus DD mode).
#
# A scenario passes when the live system itself is up: its first DHCP
# request is in the VM's packet capture. Nothing before the live root
# (firmware, Ventoy, Limine, the initramfs) asks for an address: the NIC has
# no option ROM. Screens are kept in WORK/shots.
#
#   tests/e2e/medium-x86_64.sh ISO WORK_DIR [SCENARIO...]
#
# Needs qemu-system-x86 ovmf libarchive-tools mtools exfatprogs python3 and
# sudo (losetup, mount) for the exFAT and Ventoy sticks; /dev/kvm for speed.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
WORK=${2:?work dir}
shift 2
SCENARIOS=("$@")
((${#SCENARIOS[@]})) || SCENARIOS=(iso-file image files ventoy)
TIMEOUT=${MEDIUM_E2E_TIMEOUT:-420}
VENTOY_VERSION=1.1.18
VENTOY_SHA256=d86ff9de63d94c8b8f1f6b14d23c55af4b88e8207bf2893890892a6a97b1ad54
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

rm -rf -- "$WORK/iso" && mkdir -p -- "$WORK/iso" "$WORK/shots"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
opts=$(bsdtar -xOf "$ISO" EFI/BOOT/limine.conf | sed -n 's/^[[:space:]]*cmdline:[[:space:]]*//p' | head -n1)
[[ $opts == *archisosearchuuid=* ]] || die "the ISO's first Limine entry has no archisosearchuuid: '$opts'"

loopdev=''
cleanup() {
    if [[ -n $loopdev ]]; then
        sudo umount "$WORK/mnt" 2>/dev/null || true
        sudo losetup -d "$loopdev" 2>/dev/null || true
    fi
}
trap cleanup EXIT
attach() { # attach IMAGE: loop device with partitions, in $loopdev
    loopdev=$(sudo losetup -f --show -P "$1")
    sudo udevadm settle 2>/dev/null || true
}
detach() {
    sudo umount "$WORK/mnt" 2>/dev/null || true
    sudo losetup -d "$loopdev"
    loopdev=''
}

make_ventoy() { # make_ventoy IMAGE
    local tgz=$WORK/ventoy-$VENTOY_VERSION-linux.tar.gz
    if [[ ! -f $tgz ]]; then
        curl -fsSL --retry 5 -o "$tgz" \
            "https://github.com/ventoy/Ventoy/releases/download/v$VENTOY_VERSION/ventoy-$VENTOY_VERSION-linux.tar.gz"
    fi
    echo "$VENTOY_SHA256  $tgz" | sha256sum -c --quiet - || die "Ventoy download does not match its pinned SHA-256"
    rm -rf -- "$WORK/ventoy" && mkdir -p -- "$WORK/ventoy"
    tar -xzf "$tgz" -C "$WORK/ventoy" --strip-components=2 # ./ventoy-X.Y.Z/
    truncate -s 4G "$1"
    attach "$1"
    (cd "$WORK/ventoy" && printf 'y\ny\n' | sudo sh Ventoy2Disk.sh -I -g "$loopdev") >"$WORK/ventoy-install.log" 2>&1 ||
        { cat "$WORK/ventoy-install.log" >&2; say "FAIL ventoy: Ventoy2Disk.sh failed"; return 1; }
    # Ventoy2Disk.sh writes its own partition with `xzcat | dd bs=512
    # count=...` and no iflag=fullblock: a short read from the pipe ends it
    # early and leaves the end of the partition, ventoy_x64.efi among it,
    # zero. Ventoy's GRUB then cannot chain-load ("cannot load image") and
    # falls back to its GRUB2-like path, which a real stick never takes. So
    # the partition is written again from Ventoy's image and compared.
    # (Learned from the third-party distro's ISO Ventoy disk test.)
    sudo partprobe "$loopdev" 2>/dev/null || true
    sudo udevadm settle 2>/dev/null || true
    local p2 img=$WORK/ventoy.disk.img
    p2=$(sudo partx -g -o START -n 2 "$loopdev" | tr -d ' ')
    [[ $p2 =~ ^[0-9]+$ ]] || { say "FAIL ventoy: no second partition on the Ventoy stick"; detach; return 1; }
    xzcat "$WORK/ventoy/ventoy/ventoy.disk.img.xz" >"$img"
    sudo dd if="$img" of="$loopdev" bs=512 seek="$p2" conv=notrunc,fsync status=none
    if [[ $(sudo dd if="$loopdev" bs=512 skip="$p2" count=$(($(stat -c %s "$img") / 512)) status=none | sha256sum) != "$(sha256sum <"$img")" ]]; then
        say "FAIL ventoy: Ventoy's partition does not match its image"; detach; return 1
    fi
    mkdir -p -- "$WORK/mnt"
    sudo mount "${loopdev}p1" "$WORK/mnt"
    sudo mkdir -p "$WORK/mnt/Linux ISOs" "$WORK/mnt/ventoy"
    sudo cp -- "$ISO" "$WORK/mnt/Linux ISOs/simurvan test.iso"
    # No second menu: Enter on the ISO boots it in normal mode.
    echo '{ "control": [ { "VTOY_SECONDARY_BOOT_MENU": "0" } ] }' | sudo tee "$WORK/mnt/ventoy/ventoy.json" >/dev/null
    sudo umount "$WORK/mnt"
    sync
    detach
}

make_iso_file() { # make_iso_file IMAGE
    truncate -s 4G "$1"
    printf 'label: gpt\n,,EBD0A0A2-B9E5-4433-87C0-68B6B72699C7\n' | sfdisk -q "$1"
    attach "$1"
    sudo mkfs.exfat -L MULTIBOOT "${loopdev}p1" >/dev/null
    mkdir -p -- "$WORK/mnt"
    sudo mount "${loopdev}p1" "$WORK/mnt"
    sudo mkdir -p "$WORK/mnt/isos/linux"
    sudo cp -- "$ISO" "$WORK/mnt/isos/linux/simurvan.iso"
    sync
    detach
}

make_files() { # make_files IMAGE: FAT32, the ISO's files copied (Rufus ISO mode)
    local part=$WORK/files-part.img
    rm -f -- "$part"
    truncate -s 3G "$part"
    mformat -i "$part" -F -v RUFUSISO ::
    rm -rf -- "$WORK/tree" && mkdir -p -- "$WORK/tree"
    bsdtar -xf "$ISO" -C "$WORK/tree"
    chmod -R u+rw "$WORK/tree"
    MTOOLS_SKIP_CHECK=1 mcopy -s -i "$part" "$WORK/tree"/* ::/
    rm -rf -- "$WORK/tree"
    truncate -s 3100M "$1"
    printf 'label: gpt\nstart=2048, size=%s, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7\n' \
        $(($(stat -c %s "$part") / 512)) | sfdisk -q "$1"
    dd if="$part" of="$1" bs=1M seek=1 conv=notrunc status=none
    rm -f -- "$part"
}

# disks_ok NAME (ADR 0310): what `simurvan-installer --disks` said on the
# serial log: the boot disk is the USB stick (the one disk on the
# usb-storage device: /dev/sd*), refused for that reason; the machine's own
# disk (/dev/vda) is offered. A stick the install does not refuse could be
# erased while the ISO runs from it.
disks_ok() {
    local name=$1 out stick
    out=$(sed -n '/E2E-DISKS-BEGIN/,/E2E-DISKS-END/p' -- "$WORK/$name.log" | tr -d '\r')
    if [[ -z $out ]]; then
        say "FAIL $name: the live system did not say which disks it offers (screen $WORK/shots/$name-disks.png)"
        return 1
    fi
    printf '%s\n' "$out" | sed "s/^/    $name disks: /"
    stick=$(sed -nE 's|^boot (/dev/sd[a-z]+)$|\1|p' <<<"$out")
    if [[ -z $stick ]]; then
        say "FAIL $name: the boot disk is not the USB stick ($(grep -m1 '^boot ' <<<"$out"))"
        return 1
    fi
    grep -qxF "disk $stick refused: the Simurvan ISO runs from this disk" <<<"$out" ||
        { say "FAIL $name: the stick $stick is not refused as the disk the ISO runs from"; return 1; }
    grep -qxF "disk /dev/vda offered" <<<"$out" ||
        { say "FAIL $name: the machine's own disk /dev/vda is not offered"; return 1; }
    say "PASS $name: the install offers /dev/vda and refuses the stick $stick"
}

# stop_keys NAME SHOOTER: the keys qmp_shots.py sends again and again
# (Ventoy's menu) stop before the runner types on tty2 itself (ADR 0310,
# Greptile on #367: an Enter landing inside the disk check ran a half-typed
# command). qmp_shots.py looks at the stop file between two keys and acks
# it, so once the ack is there no key is on its way; a helper that already
# ended sends none either. Neither in 30 s: the check is not to be trusted.
stop_keys() {
    local name=$1 shooter=$2 stop=$WORK/keys-stop-$1 i
    [[ $name == ventoy ]] || return 0
    : >"$stop"
    for ((i = 0; i < 60; i++)); do
        [[ -e $stop.ack ]] && return 0
        kill -0 "$shooter" 2>/dev/null || return 0
        sleep 0.5
    done
    say "FAIL $name: the Enter keys for Ventoy's menu did not stop before the disk check"
    return 1
}

# boot NAME STICK MODE: MODE is firmware (OVMF boots the stick) or direct
# (the ISO's kernel and initramfs with its Limine options).
boot() {
    local name=$1 stick=$2 mode=$3 sock=$WORK/qmp-$1.sock diag=$WORK/qmp-$1-diag.sock pcap=$WORK/$1.pcap shooter
    local extra=()
    cp -- "${code/CODE/VARS}" "$WORK/vars-$name.fd"
    rm -f -- "$sock" "$diag" "$pcap" "$WORK/keys-stop-$name" "$WORK/keys-stop-$name.ack"
    if [[ $mode == direct ]]; then
        extra=(-kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux"
            -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img"
            -append "$opts console=tty0 console=ttyS0,115200")
    fi
    : >"$WORK/$name.log"
    # The machine's own disk (ADR 0310): the install must offer it and
    # refuse the stick the ISO runs from.
    rm -f -- "$WORK/internal.img"
    truncate -s 24G "$WORK/internal.img"
    if [[ $name == ventoy ]]; then
        # Enter, again and again: Ventoy's menu (the one ISO, normal mode;
        # ventoy.json turns its second menu off); after that the keys land
        # nowhere that matters.
        QMP_TYPE_TEXT='' QMP_TYPE_START=20 QMP_TYPE_EVERY=8 QMP_TYPE_STOP_FILE=$WORK/keys-stop-$name \
            python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 2 "$WORK/$name.log" &
    else
        python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" 2 &
    fi
    shooter=$!
    timeout "$TIMEOUT" qemu-system-x86_64 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" -qmp "unix:$diag,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/vars-$name.fd" \
        -device qemu-xhci,id=xhci \
        -drive "if=none,id=stick,format=raw,file=$stick" \
        -device usb-storage,bus=xhci.0,drive=stick,removable=on,bootindex=1 \
        -drive "if=virtio,format=raw,file=$WORK/internal.img" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -object "filter-dump,id=dump,netdev=n0,file=$pcap" \
        -vga std -display none -serial "file:$WORK/$name.log" -no-reboot "${extra[@]}" &
    local qemu=$! end=$((SECONDS + TIMEOUT)) up=0
    while ((SECONDS < end)) && kill -0 "$qemu" 2>/dev/null; do
        if [[ -s $pcap ]] && python3 -c '
import sys
d = open(sys.argv[1], "rb").read()
sys.exit(0 if b"\x63\x82\x53\x63" in d else 1)' "$pcap"; then
            up=1
            break
        fi
        sleep 3
    done
    sleep 5 # a last screen
    # ADR 0310: up, the live system is asked which disks the install would
    # offer (qmp_diag.py, tty2 to the serial log).
    local keys_stopped=1
    if ((up)) && kill -0 "$qemu" 2>/dev/null; then
        stop_keys "$name" "$shooter" || keys_stopped=0
    fi
    if ((up && keys_stopped)) && kill -0 "$qemu" 2>/dev/null; then
        QMP_DIAG_MODE=disks python3 "$HERE/qmp_diag.py" "$diag" "$WORK/shots" "$name" || true
        sleep 3
    fi
    # A live system that never came up is asked why before it is stopped
    # (ADR 0184): the installer's details (D) and, from tty2, the boot's
    # journal, the links and the medium check's word on the serial log. A
    # firmware boot has the stick's own command line, no serial console.
    if ((!up)) && kill -0 "$qemu" 2>/dev/null; then
        python3 "$HERE/qmp_diag.py" "$diag" "$WORK/shots" "$name" || true
        sleep 2
    fi
    kill "$qemu" 2>/dev/null || true
    wait "$qemu" 2>/dev/null || true
    wait "$shooter" 2>/dev/null || true
    # Normal mode chain-loads the ISO's own loader (Limine); "cannot load
    # image" means Ventoy fell back to its own GRUB instead, a path a whole
    # stick on a real machine does not take.
    if ((up)) && [[ $name == ventoy ]] && grep -qaF 'cannot load image' "$WORK/$name.log"; then
        say "FAIL ventoy: Ventoy could not chain-load the ISO's loader (cannot load image)"
        return 1
    fi
    if ((up && !keys_stopped)); then
        return 1
    fi
    if ((up)) && ! disks_ok "$name"; then
        return 1
    fi
    if ((up)); then
        say "PASS $name: the live system started from the stick"
    else
        say "FAIL $name: the live system never came up (screens in $WORK/shots/$name-*)"
        # The serial console's last lines, so the runner's own output says
        # where the boot stopped.
        tail -n 40 -- "$WORK/$name.log" | tr -d '\r' | sed "s/^/    $name serial: /"
        # What the guest said when asked (qmp_diag.py): the network, the
        # USB stick and the medium check, in the whole journal in the log.
        if grep -qaF E2E-DIAG-BEGIN "$WORK/$name.log"; then
            sed -n '/E2E-DIAG-BEGIN/,/E2E-DIAG-END/p' -- "$WORK/$name.log" | tr -d '\r' |
                grep -aiE 'networkd|network|medium|usb|sd[a-z]|scsi|I/O error|timed out|fail|state=|^[0-9]+ ' |
                tail -n 80 | sed "s/^/    $name guest: /"
        else
            say "$name: the guest did not answer on tty2 (screens $WORK/shots/$name-details.png, $name-tty2.png)"
        fi
        return 1
    fi
}

failed=()
for s in "${SCENARIOS[@]}"; do
    stick=$WORK/stick-$s.img
    rm -f -- "$stick"
    say "scenario $s"
    case $s in
        ventoy) make_ventoy "$stick" && boot ventoy "$stick" firmware || failed+=("$s") ;;
        iso-file) make_iso_file "$stick" && boot iso-file "$stick" direct || failed+=("$s") ;;
        files) make_files "$stick" && boot files "$stick" firmware || failed+=("$s") ;;
        image) cp -- "$ISO" "$stick" && boot image "$stick" firmware || failed+=("$s") ;;
        *) die "unknown scenario $s" ;;
    esac
    rm -f -- "$stick"
done
((${#failed[@]} == 0)) || die "failed: ${failed[*]}"
say "PASS every way of putting the ISO on a stick"
