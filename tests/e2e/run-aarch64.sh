#!/usr/bin/env bash
# Run the simurvan end-to-end test in a disposable aarch64 VM (QEMU, no KVM
# needed): Arch Linux Ports from the pinned copy (ADR 0016) on a real btrfs disk with the simurvan layout, a
# separate FAT /boot, real pacman, snapper and btrfs. Two boots: stage 1
# sets up and runs the update tests and a rollback; stage 2 checks the
# rolled-back system and cuts the power mid-update; stage 3 checks that
# the boot recovered it. See tests/e2e/guest.sh for what is tested.
#
# Needs root (to build the disk images), and on an apt-based host:
#   qemu-system-arm btrfs-progs dosfstools mtools linux-image-arm64
#
#   sudo tests/e2e/run-aarch64.sh ROOTFS_DIR SIMURVAN_BIN|--installed WORK_DIR
#
# ROOTFS_DIR is made by packaging/aarch64-rootfs.sh (base, snapper,
# btrfs-progs, pacman-contrib, fakeroot); it is modified in place.
# --installed: the simurvan package is in it already (built for aarch64
# and installed from [simurvan], ADR 0018 step 5), so nothing is copied in;
# SIMURVAN_BIN instead stages that binary where the package would put it. The VM boots the host's arm64 kernel, whose
# modules are copied into the guest and registered as the kernel "linux".

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/../.." && pwd)
ROOTFS=${1:?rootfs dir}
BIN=${2:?simurvan binary}
WORK=${3:?work dir}
KVER=$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -name '*arm64' -printf '%f\n' | sort | tail -n1)
[[ -n $KVER ]] || { echo "no arm64 kernel in /usr/lib/modules" >&2; exit 2; }
VMLINUZ=/boot/vmlinuz-$KVER
INITRD=/boot/initrd.img-$KVER
TIMEOUT=${E2E_TIMEOUT:-5400}
mkdir -p -- "$WORK"

say() { printf '==> %s\n' "$*"; }

prepare() {
    local s=${ROOTFS:?}
    say "slimming the rootfs and adding the kernel modules ($KVER)"
    rm -rf -- "${s:?}/usr/lib/firmware/"* "${s:?}/usr/lib/modules/"* "${s:?}/boot/"*
    # No kernel package in the pinned rootfs, so no modules directory yet.
    install -d "$s/usr/lib/modules" "$s/boot"
    cp -a "/usr/lib/modules/$KVER" "$s/usr/lib/modules/"
    echo linux >"$s/usr/lib/modules/$KVER/pkgbase"
    install -d "$s/root/e2e/boot" "$s/root/e2e/pool"
    install -m644 "$VMLINUZ" "$s/root/e2e/boot/vmlinuz-linux"
    install -m644 "$INITRD" "$s/root/e2e/boot/initramfs-linux.img"
    python3 "$HERE/make_packages.py" "$s/root/e2e/pool" >/dev/null
    install -m755 "${E2E_GUEST:-$HERE/guest.sh}" "$s/root/e2e/guest.sh"
    install -d "$s/etc/systemd/system/multi-user.target.wants"
    if [[ $BIN == --installed ]]; then
        # The package and its install script did both; check, never patch.
        [[ -x $s/usr/bin/simurvan ]] || { echo "--installed, but no /usr/bin/simurvan in $s" >&2; exit 1; }
        [[ -L $s/etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service ]] ||
            { echo "--installed, but the package did not enable simurvan-update-recover.service" >&2; exit 1; }
    else
        # simurvan's files where its package puts them (packaging/stage.sh),
        # and its recovery service enabled as the package's install script does.
        "$ROOT/packaging/stage.sh" "$s" "$BIN"
        ln -sf /usr/lib/systemd/system/simurvan-update-recover.service \
            "$s/etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service"
    fi
    install -m644 "$HERE/e2e.service" "$s/etc/systemd/system/e2e.service"
    ln -sf ../e2e.service "$s/etc/systemd/system/multi-user.target.wants/e2e.service"
    # The test writes to the serial console; a login prompt there would hang
    # up the tty under it (agetty calls vhangup), so there is none.
    ln -sf /dev/null "$s/etc/systemd/system/serial-getty@ttyAMA0.service"
    rm -rf -- "$s/var/log/e2e"
    cat >"$s/etc/fstab" <<'FSTAB'
# simurvan layout, mounted by name (never subvolid=)
/dev/vda  /                      btrfs  rw,noatime,compress=zstd,subvol=/@           0 0
/dev/vda  /.snapshots            btrfs  rw,noatime,compress=zstd,subvol=/@snapshots  0 0
/dev/vda  /home                  btrfs  rw,noatime,compress=zstd,subvol=/@home       0 0
/dev/vda  /var/log               btrfs  rw,noatime,compress=zstd,subvol=/@log        0 0
/dev/vda  /var/cache/pacman/pkg  btrfs  rw,noatime,compress=zstd,subvol=/@pkg        0 0
/dev/vdb  /boot                  vfat   rw,relatime                                  0 0
FSTAB
    echo simurvan-e2e >"$s/etc/hostname"
}

images() {
    # Next to the rootfs, so moving it in and out is a rename.
    local top
    top="$(dirname -- "$ROOTFS")/.e2e-top"
    say "building the btrfs disk (@, @snapshots, @home, @log, @pkg)"
    rm -rf -- "$top"
    mkdir -p -- "$top"
    mv -- "$ROOTFS" "$top/@"
    mkdir -p -- "$top/@snapshots" "$top/@home" "$top/@log" "$top/@pkg" "$top/@/.snapshots"
    # The subvolumes take over what the root had at their mount points.
    mv -- "$top/@/home/"* "$top/@home/" 2>/dev/null || true
    mv -- "$top/@/var/log/"* "$top/@log/" 2>/dev/null || true
    mv -- "$top/@/var/cache/pacman/pkg/"* "$top/@pkg/" 2>/dev/null || true
    rm -f -- "$WORK/root.img"
    truncate -s 8G "$WORK/root.img"
    mkfs.btrfs -q -f --compress zstd:3 --rootdir "$top" \
        -u rw:@ -u rw:@snapshots -u rw:@home -u rw:@log -u rw:@pkg "$WORK/root.img"
    mv -- "$top/@" "$ROOTFS"
    rm -rf -- "$top"
    say "building the FAT /boot disk"
    rm -f -- "$WORK/boot.img"
    truncate -s 256M "$WORK/boot.img"
    mkfs.vfat -n BOOT "$WORK/boot.img" >/dev/null
}

boot() { # boot <stage>
    say "booting the VM, stage $1 (serial log: $WORK/stage$1.log)"
    timeout "$TIMEOUT" qemu-system-aarch64 -machine virt -cpu max -smp 2 -m "${E2E_MEM:-1536}" \
        -kernel "$VMLINUZ" -initrd "$INITRD" \
        -append "root=/dev/vda rootfstype=btrfs rootflags=subvol=@ rw console=ttyAMA0 loglevel=4" \
        -drive "file=$WORK/root.img,if=virtio,format=raw" \
        -drive "file=$WORK/boot.img,if=virtio,format=raw" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$WORK/stage$1.log" -no-reboot || true
}

prepare
images
boot 1
if [[ -n ${E2E_GUEST:-} ]]; then exit 0; fi
grep -q 'E2E-STAGE-DONE 1' "$WORK/stage1.log" || { grep 'E2E' "$WORK/stage1.log" || true; echo "stage 1 did not finish" >&2; exit 1; }
boot 2
# Stage 2 ends by cutting the power in the middle of an update (sysrq b:
# no sync, no shutdown); stage 3 checks the boot recovered it.
if grep -q 'E2E-STAGE-DONE 2' "$WORK/stage2.log"; then
    boot 3
fi
grep 'E2E: ' "$WORK"/stage*.log | sed 's/^[^:]*log://' || true
grep -q 'E2E-RESULT PASS' "$WORK"/stage*.log
