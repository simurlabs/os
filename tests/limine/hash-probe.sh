#!/usr/bin/env bash
# What ADR 0147 rests on, checked on real UEFI firmware (QEMU + OVMF, the
# real chain: firmware -> Limine's BOOTX64.EFI -> Linux; never QEMU
# -kernel): with the BLAKE2b of limine.conf enrolled in the pinned Limine
# binary and every file the config names pinned by its own BLAKE2b, as
# iso/limine-iso.sh makes the ISO, Limine starts the kernel of an
# unchanged ESP and refuses one whose config, kernel or initramfs changed.
# Each refusal has its control: the same change with the hashes made
# again boots, so it is the hash that refused, not a broken file. The
# enrollment here is tests/e2e/iso-esp.sh's esp_enroll (what the ISO E2E
# uses after it edits the ESP's config), held to the package's own
# `limine enroll-config` byte for byte when this runner can run it.
#
#   intact      the config and files as written           -> boots
#   config      a word added to cmdline, not re-enrolled  -> no kernel
#   config-ok   the same, enrolled again                  -> boots, with the word
#   kernel      a byte added to the kernel                -> no kernel
#   kernel-ok   the same, its hash and enrollment again   -> boots
#   initramfs   zeros added to the initramfs              -> no kernel
#   initrd-ok   the same, its hash and enrollment again   -> boots
#   unpinned    the kernel's #hash taken off, enrolled    -> boots (no Secure
#               Boot: an enrolled config alone does not require hashes;
#               the ISO's config pins every file, iso_limine_test.sh)
#
#   tests/limine/hash-probe.sh WORKDIR
# Needs: curl bsdtar zstd cpio mkfs.fat mtools sgdisk b2sum
# qemu-system-x86_64 OVMF.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
W=$(mkdir -p -- "${1:?WORKDIR}" && cd -- "$1" && pwd)
die() { printf 'limine-hash-probe: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }
PASS=0 FAIL=0
check() { # check NAME CMD...
    if "${@:2}"; then PASS=$((PASS + 1)); echo "PASS $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi
}

# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
# shellcheck source=tests/e2e/iso-esp.sh
source "$ROOT/tests/e2e/iso-esp.sh"
DAY=$ARCHIVE_URL/$SNAPSHOT
for t in curl bsdtar zstd cpio mkfs.fat mcopy mmd sgdisk b2sum qemu-system-x86_64; do command -v "$t" >/dev/null || die "$t is missing"; done
code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware"
vars=${code/CODE/VARS}
[[ -f $vars ]] || die "no OVMF variable store next to $code"

# The day's file name of a package, from the day's database.
pkgfile() { # pkgfile REPO NAME
    [[ -f $W/$1.db ]] || curl -fsSL --retry 5 -o "$W/$1.db" "$DAY/$1/os/x86_64/$1.db"
    bsdtar -xOf "$W/$1.db" "$2-[0-9]*/desc" 2>/dev/null | awk '/^%FILENAME%$/ { getline; print; exit }'
}
fetch() { # fetch REPO NAME -> extracted under $W/pkg/NAME
    local f
    f=$(pkgfile "$1" "$2")
    [[ -n $f ]] || die "$2 not in $1 on $SNAPSHOT"
    [[ -d $W/pkg/$2 ]] && return 0
    curl -fsSL --retry 5 -o "$W/$f" "$DAY/$1/os/x86_64/$f"
    mkdir -p "$W/pkg/$2"
    bsdtar -xf "$W/$f" -C "$W/pkg/$2"
    say "$2: $f"
}
fetch extra limine
fetch core linux
fetch extra busybox
LIMINE_VER=$(pkgfile extra limine)
[[ $LIMINE_VER == "limine-$LIMINE-x86_64.pkg.tar."* ]] ||
    die "$SNAPSHOT has $LIMINE_VER, but snapshot.conf pins limine $LIMINE: run packaging/move-snapshot.sh or fix LIMINE"
efi=$W/pkg/limine/usr/share/limine/BOOTX64.EFI
[[ -f $efi ]] || die "no BOOTX64.EFI in the limine package"
[[ $(limine_enrolled "$efi") == "$LIMINE_B2_NONE" ]] || die "the package's BOOTX64.EFI has no empty config hash"
kver=$(basename "$(find "$W/pkg/linux/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d | head -n1)")
vmlinuz=$W/pkg/linux/usr/lib/modules/$kver/vmlinuz
[[ -f $vmlinuz ]] || die "no vmlinuz in the linux package"

# esp_enroll against the package's own program, where it runs here (a
# runner older than the snapshot may lack its libc).
prog=${LIMINE_TEST_PROGRAM:-$W/pkg/limine/usr/bin/limine}
cp "$efi" "$W/enroll-tool.efi"
cp "$efi" "$W/enroll-ours.efi"
h=$(printf 'Simurvan hash probe\n' | b2sum | cut -d' ' -f1)
if "$prog" enroll-config --quiet "$W/enroll-tool.efi" "$h" 2>/dev/null; then
    esp_enroll "$W/enroll-ours.efi" "$h"
    check "esp_enroll writes what the package's limine enroll-config writes" cmp -s "$W/enroll-ours.efi" "$W/enroll-tool.efi"
else
    echo "NOTE the package's limine program does not run on this runner; esp_enroll is held to it by tests/iso_limine_test.sh (LIMINE_TEST_PROGRAM)"
fi

# initramfs: static busybox, /init prints the command line and powers off.
ir=$W/initramfs
rm -rf "$ir" && mkdir -p "$ir"/{bin,proc,sys,dev}
install -m755 "$W/pkg/busybox/usr/bin/busybox" "$ir/bin/busybox"
cat >"$ir/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc
echo "PROBE cmdline=$(cat /proc/cmdline)"
echo "PROBE-DONE"
poweroff -f
INIT
chmod 755 "$ir/init"
(cd "$ir" && find . | cpio -o -H newc --quiet) | gzip -9 >"$W/initramfs.img"

# conf KERNEL INITRAMFS EXTRA [nohash]: the probe's limine.conf, its files pinned.
conf() {
    local kh ih
    kh="#$(limine_b2 "$1")" ih="#$(limine_b2 "$2")"
    [[ ${4:-} != nohash ]] || kh=''
    printf '%s\n' 'timeout: 0' 'serial: yes' '' '/probe' '    protocol: linux' \
        "    path: boot():/vmlinuz-linux$kh" "    module_path: boot():/initramfs.img$ih" \
        "    cmdline: console=ttyS0 earlyprintk=serial,ttyS0,115200 panic=10 probe.case=$3"
}
# esp NAME KERNEL INITRAMFS CONF ENROLL: a disk with an ESP holding Limine
# with ENROLL's BLAKE2b enrolled, CONF in /limine, the kernel and initramfs.
esp() {
    local img=$W/$1.esp disk=$W/$1.disk
    cp "$efi" "$W/$1.efi"
    esp_enroll "$W/$1.efi" "$(limine_b2 "$5")"
    rm -f "$img" "$disk"
    mkfs.fat -F 32 -n SIMESP -C "$img" $((64 * 1024)) >/dev/null
    MTOOLS_SKIP_CHECK=1 mmd -i "$img" ::/EFI ::/EFI/BOOT ::/limine
    MTOOLS_SKIP_CHECK=1 mcopy -i "$img" "$W/$1.efi" ::/EFI/BOOT/BOOTX64.EFI
    MTOOLS_SKIP_CHECK=1 mcopy -i "$img" "$4" ::/limine/limine.conf
    MTOOLS_SKIP_CHECK=1 mcopy -i "$img" "$2" ::/vmlinuz-linux
    MTOOLS_SKIP_CHECK=1 mcopy -i "$img" "$3" ::/initramfs.img
    truncate -s 72M "$disk"
    sgdisk -o -n 1:2048:+64M -t 1:ef00 -c 1:ESP "$disk" >/dev/null
    sgdisk -i 1 "$disk" | grep -q 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' || die "the ESP partition was not created on $disk"
    dd if="$img" of="$disk" bs=1M seek=1 conv=notrunc status=none
    rm -f "$img"
}

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm
ok_limit=60 no_limit=25
[[ $accel = tcg ]] && ok_limit=400 no_limit=150
# boot NAME EXPECT: EXPECT is kernel (retried on a hang, as probe.sh does)
# or none (one boot to the limit; a refusal waits at Limine's panic).
boot() {
    local name=$1 expect=$2 try rc limit=$ok_limit
    [[ $expect == none ]] && limit=$no_limit
    for try in 1 2 3; do
        rc=0
        cp "$vars" "$W/$name.vars"
        rm -f "$W/$name.qmp"
        timeout "$limit" qemu-system-x86_64 -machine q35,accel=$accel -m 512 -smp 1 -no-reboot \
            -drive if=pflash,format=raw,unit=0,readonly=on,file="$code" \
            -drive if=pflash,format=raw,unit=1,file="$W/$name.vars" \
            -drive if=none,id=d0,file="$W/$name.disk",format=raw -device ide-hd,drive=d0,bootindex=1 \
            -display none -serial file:"$W/$name.log" -monitor none -net none \
            -qmp unix:"$W/$name.qmp",server=on,wait=off &
        local qpid=$!
        if [[ $expect == none ]]; then
            sleep $((limit - 5))
            python3 "$ROOT/tests/limine/qmp_screen.py" "$W/$name.qmp" "$W/$name.ppm" >/dev/null 2>&1 || true
        fi
        wait "$qpid" || rc=$?
        tr -d '\r' <"$W/$name.log" >"$W/$name.txt"
        [[ $expect == kernel ]] && ! grep -aqE '^PROBE-DONE|Kernel panic' "$W/$name.txt" && {
            echo "--- $name did not boot (try $try, qemu exit $rc); again"
            continue
        }
        break
    done
    echo "--- $name: qemu exit $rc"
    grep -avE '^\s*$' "$W/$name.txt" | grep -aE 'PROBE|match|Limine|limine|panic|PANIC|Linux version' | tail -n 6 | cut -c1-200 || true
}
ran() { grep -aq '^PROBE-DONE' "$W/$1.txt"; }
no_kernel() { ! grep -aqE '^PROBE|Linux version' "$W/$1.txt"; }
# Limine's serial terminal places each character by an escape sequence.
said_mismatch() { sed 's/\x1b\[[0-9;=?]*[A-Za-z]//g' "$W/$1.txt" | grep -aq 'PANIC: Blake2b hash for URI .* does not match'; }

say "Limine $LIMINE_VER, linux $kver, $accel"
k=$vmlinuz i=$W/initramfs.img
conf "$k" "$i" intact >"$W/intact.conf"
esp intact "$k" "$i" "$W/intact.conf" "$W/intact.conf"
boot intact kernel
check "intact: the pinned kernel and initramfs boot with the config enrolled" ran intact

sed 's/probe.case=intact/probe.case=intact init=\/bin\/sh/' "$W/intact.conf" >"$W/config.conf"
esp config "$k" "$i" "$W/config.conf" "$W/intact.conf"
boot config none
check "config: an edited config with the old enrollment starts no kernel" no_kernel config
esp config-ok "$k" "$i" "$W/config.conf" "$W/config.conf"
boot config-ok kernel
check "config-ok: the same config enrolled again boots" ran config-ok
check "config-ok: …with the edited command line" grep -aq '^PROBE cmdline=.*init=/bin/sh' "$W/config-ok.txt"

{ cat "$k"; printf '\0'; } >"$W/vmlinuz-changed"
esp kernel "$W/vmlinuz-changed" "$i" "$W/intact.conf" "$W/intact.conf"
boot kernel none
check "kernel: a changed kernel under its old hash is not started" no_kernel kernel
check "kernel: …and Limine says its hash does not match (serial)" said_mismatch kernel
conf "$W/vmlinuz-changed" "$i" intact >"$W/kernel-ok.conf"
esp kernel-ok "$W/vmlinuz-changed" "$i" "$W/kernel-ok.conf" "$W/kernel-ok.conf"
boot kernel-ok kernel
check "kernel-ok: the same kernel with its hash made again boots" ran kernel-ok

{ cat "$i"; head -c 4096 /dev/zero; } >"$W/initramfs-changed"
esp initramfs "$k" "$W/initramfs-changed" "$W/intact.conf" "$W/intact.conf"
boot initramfs none
check "initramfs: a changed initramfs under its old hash is not started" no_kernel initramfs
check "initramfs: …and Limine says its hash does not match (serial)" said_mismatch initramfs
conf "$k" "$W/initramfs-changed" intact >"$W/initrd-ok.conf"
esp initrd-ok "$k" "$W/initramfs-changed" "$W/initrd-ok.conf" "$W/initrd-ok.conf"
boot initrd-ok kernel
check "initrd-ok: the same initramfs with its hash made again boots" ran initrd-ok

conf "$k" "$i" unpinned nohash >"$W/unpinned.conf"
esp unpinned "$k" "$i" "$W/unpinned.conf" "$W/unpinned.conf"
boot unpinned kernel
check "unpinned: without Secure Boot an enrolled config may load an unhashed file (why the ISO pins each)" ran unpinned

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
