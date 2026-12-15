#!/usr/bin/env bash
# What ADR 0021's trial boot rests on, checked on real UEFI firmware (QEMU +
# OVMF, the real chain: firmware -> Limine's BOOTX64.EFI -> Linux; never
# QEMU -kernel). The pinned Limine, kernel and busybox come from the
# snapshot day (packaging/snapshot.conf). A tiny initramfs prints which
# entry booted and what the Boot Loader Interface variables hold, writes
# the next variables through efivarfs (as simurvan-system will) and powers
# off. The menu is laid out as Simurvan's (ADR 0178): `Simurvan` on top,
# the rest in the collapsed `Advanced options` directory, every variable
# naming an entry by the identifier Limine derives from its path
# (`Advanced options/Previous kernel (A)` is
# `Advanced-options.Previous-kernel--A-`; crates/simurvan-system's
# limine::bli_id, held to this file by a test). Boots, one VM and one
# OVMF variable store throughout (probe-x: the entry, by its cmdline):
#
#   0  no variables                      -> entry 1 (probe-a, Simurvan)
#      sets LoaderEntryDefault=<Previous kernel (A)>
#   1  default set, no default_entry     -> probe-b, inside the directory
#      sets LoaderEntryOneShot=<New kernel (trial)>
#   2  one-shot                          -> probe-c, and the one-shot is gone
#      sets LoaderEntryOneShot=<Broken initramfs> (bad initramfs, panic=5)
#   -  trial of a broken entry           -> kernel panic, the VM resets
#   3  after the failed trial            -> probe-b (the default), one-shot gone
#      deletes LoaderEntryDefault
#   4  no variables again                -> probe-a
#      sets LoaderEntryDefault=<Previous kernel (A)>, LoaderEntryOneShot=<Not a kernel>
#   -  a one-shot whose kernel is not one -> recorded
#   5  after it                          -> probe-b
#      sets LoaderEntryDefault=simurvan-previous-a (the flat identifier)
#   6  a flat identifier in the menu      -> probe-a: it names nothing, so
#      Limine starts entry 1 (why a config changes layout only while no
#      variable names an entry); deletes LoaderEntryDefault
#
#   tests/limine/probe.sh WORKDIR
# Needs: curl bsdtar zstd cpio mkfs.fat mtools sgdisk qemu-system-x86_64 OVMF.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
W=$(mkdir -p -- "${1:?WORKDIR}" && cd -- "$1" && pwd)
die() { printf 'limine-probe: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }
PASS=0 FAIL=0
check() { # check NAME CMD...
    if "${@:2}"; then PASS=$((PASS + 1)); echo "PASS $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi
}

# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
DAY=$ARCHIVE_URL/$SNAPSHOT
for t in curl bsdtar zstd cpio mkfs.fat mcopy mmd sgdisk qemu-system-x86_64; do command -v "$t" >/dev/null || die "$t is missing"; done
code='' vars=''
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
# The version this probe proves is the one snapshot.conf pins (ADR 0021).
[[ $LIMINE_VER == "limine-$LIMINE-x86_64.pkg.tar."* ]] ||
    die "$SNAPSHOT has $LIMINE_VER, but snapshot.conf pins limine $LIMINE: run packaging/move-snapshot.sh or fix LIMINE"
efi=$W/pkg/limine/usr/share/limine/BOOTX64.EFI
[[ -f $efi ]] || die "no BOOTX64.EFI in the limine package"
kver=$(basename "$(find "$W/pkg/linux/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d | head -n1)")
vmlinuz=$W/pkg/linux/usr/lib/modules/$kver/vmlinuz
[[ -f $vmlinuz ]] || die "no vmlinuz in the linux package"

# initramfs: static busybox, efivarfs if it is a module, /init.
ir=$W/initramfs
rm -rf "$ir" && mkdir -p "$ir"/{bin,proc,sys,dev,tmp,lib/modules}
install -m755 "$W/pkg/busybox/usr/bin/busybox" "$ir/bin/busybox"
if ko=$(find "$W/pkg/linux/usr/lib/modules/$kver" -name 'efivarfs.ko*' | head -n1) && [[ -n $ko ]]; then
    case $ko in *.zst) zstd -qdc "$ko" >"$ir/lib/modules/efivarfs.ko" ;; *) cp "$ko" "$ir/lib/modules/efivarfs.ko" ;; esac
fi
cat >"$ir/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
[ -f /lib/modules/efivarfs.ko ] && insmod /lib/modules/efivarfs.ko
mount -t efivarfs efivarfs /sys/firmware/efi/efivars || echo "PROBE-ERROR no efivarfs"
V=/sys/firmware/efi/efivars
BLI=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
ST=$V/SimurvanProbeStep-6d1b9b9e-5f3a-4c55-9a3e-2b7c1d0e4f11
# value of a UTF-16 variable, as ASCII
get() { [ -e "$V/$1-$BLI" ] && tail -c +5 "$V/$1-$BLI" | tr -d '\000' || echo none; }
# a list variable (LoaderEntries): each identifier followed by a comma
list() {
    [ -e "$V/$1-$BLI" ] || { echo none; return; }
    tail -c +5 "$V/$1-$BLI" | od -An -v -tu2 |
        awk '{ for (i = 1; i <= NF; i++) if ($i == 0) printf ","; else printf "%c", $i }'
}
# efivarfs takes a variable in one write: build it, then cat it in.
setvar() { # setvar FILE ASCII-VALUE UTF16(yes/no)
    [ -e "$1" ] && chattr -i "$1"
    printf '\007\000\000\000' >/tmp/v
    if [ "$3" = yes ]; then
        echo -n "$2" | sed 's/./&\n/g' | while read -r c; do [ -n "$c" ] && printf '%s\000' "$c"; done >>/tmp/v
        printf '\000\000' >>/tmp/v
    else
        printf '%s' "$2" >>/tmp/v
    fi
    cat /tmp/v >"$1" || echo "PROBE-ERROR cannot write $1"
}
delvar() { [ -e "$1" ] && { chattr -i "$1"; rm -f "$1"; }; }
step=0; [ -e "$ST" ] && step=$(tail -c +5 "$ST")
entry=$(sed -n 's/.*probe\.entry=\([^ ]*\).*/\1/p' /proc/cmdline)
echo "PROBE step=$step entry=$entry oneshot=$(get LoaderEntryOneShot) default=$(get LoaderEntryDefault) selected=$(get LoaderEntrySelected) entries=$(list LoaderEntries)"
case $step in
    0) setvar "$V/LoaderEntryDefault-$BLI" "Advanced-options.Previous-kernel--A-" yes ;;
    1) setvar "$V/LoaderEntryOneShot-$BLI" "Advanced-options.New-kernel--trial-" yes ;;
    2) setvar "$V/LoaderEntryOneShot-$BLI" "Advanced-options.Broken-initramfs" yes ;;
    3) delvar "$V/LoaderEntryDefault-$BLI" ;;
    4) setvar "$V/LoaderEntryDefault-$BLI" "Advanced-options.Previous-kernel--A-" yes
       setvar "$V/LoaderEntryOneShot-$BLI" "Advanced-options.Not-a-kernel" yes ;;
    5) setvar "$V/LoaderEntryDefault-$BLI" simurvan-previous-a yes ;;
    6) delvar "$V/LoaderEntryDefault-$BLI" ;;
esac
setvar "$ST" $((step + 1)) no
sync
echo "PROBE-DONE step=$step"
poweroff -f
INIT
chmod 755 "$ir/init"
(cd "$ir" && find . | cpio -o -H newc --quiet) | gzip -9 >"$W/initramfs.img"
head -c 4096 /dev/urandom >"$W/broken.img"
# A kernel image that is not one (a corrupted or half-written vmlinuz).
head -c $((2 * 1024 * 1024)) /dev/urandom >"$W/badkernel"

# The ESP: Limine at the removable path, the config in /limine (ADR 0021
# decision 2: no limine.conf beside the binary), kernel and initramfs.
cat >"$W/limine.conf" <<'CONF'
timeout: 0

/Simurvan
    protocol: linux
    path: boot():/vmlinuz-linux
    module_path: boot():/initramfs.img
    cmdline: console=ttyS0 earlyprintk=serial,ttyS0,115200 panic=10 probe.entry=probe-a

/Advanced options
    comment: Earlier kernels and other ways to start Simurvan

//Previous kernel (A)
    protocol: linux
    path: boot():/vmlinuz-linux
    module_path: boot():/initramfs.img
    cmdline: console=ttyS0 earlyprintk=serial,ttyS0,115200 panic=10 probe.entry=probe-b

//New kernel (trial)
    protocol: linux
    path: boot():/vmlinuz-linux
    module_path: boot():/initramfs.img
    cmdline: console=ttyS0 earlyprintk=serial,ttyS0,115200 panic=10 probe.entry=probe-c

//Not a kernel
    protocol: linux
    path: boot():/badkernel
    module_path: boot():/initramfs.img
    cmdline: console=ttyS0 probe.entry=probe-badkernel

//Broken initramfs
    protocol: linux
    path: boot():/vmlinuz-linux
    module_path: boot():/broken.img
    cmdline: console=ttyS0 earlyprintk=serial,ttyS0,115200 panic=10 probe.entry=probe-broken panic=5 rd.shell=0 rd.emergency=reboot
CONF
esp=$W/esp.img
rm -f "$esp"
mkfs.fat -F 32 -n SIMESP -C "$esp" $((96 * 1024)) >/dev/null
mmd -i "$esp" ::/EFI ::/EFI/BOOT ::/limine
mcopy -i "$esp" "$efi" ::/EFI/BOOT/BOOTX64.EFI
mcopy -i "$esp" "$W/limine.conf" ::/limine/limine.conf
mcopy -i "$esp" "$vmlinuz" ::/vmlinuz-linux
mcopy -i "$esp" "$W/initramfs.img" ::/initramfs.img
mcopy -i "$esp" "$W/broken.img" ::/broken.img
mcopy -i "$esp" "$W/badkernel" ::/badkernel
disk=$W/disk.img
rm -f "$disk"
truncate -s 100M "$disk"
# A new GPT (-o), then the ESP; checked, since the run before this one
# printed an empty table and the firmware had nothing to boot.
sgdisk -o -n 1:2048:+96M -t 1:ef00 -c 1:ESP "$disk"
sgdisk -i 1 "$disk" | grep -q 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B' || die "the ESP partition was not created"
dd if="$esp" of="$disk" bs=1M seek=1 conv=notrunc status=none
cp "$vars" "$W/vars.fd"
# What the firmware will see.
sgdisk -p "$disk" | tail -n 3
mdir -i "$esp" -/ :: | grep -E 'BOOTX64|limine|vmlinuz|initramfs|broken' || true
file "$esp" || true

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm
# No `serial: yes` in limine.conf, as in the product's config; the
# kernel's console=ttyS0 carries everything the checks read. Dropping it
# did not stop the rare hang below (still about one boot in 30 on CI,
# before the kernel's first line), so earlyprintk shows whether the
# kernel was entered at all.
# A boot that neither reached the probe nor panicked hit the time limit:
# the VM hung. That says nothing about the variables under test, so the
# boot runs again from the NVRAM it started with, and the checks never
# read a boot shifted by one. Three hangs in a row fail.
limit=60
[[ $accel = tcg ]] && limit=300
HANGS=0
boot() { # boot N -> $W/boot-N.log
    local try rc
    cp "$W/vars.fd" "$W/vars.pre"
    for try in 1 2 3; do
        rc=0
        rm -f "$W/qmp.sock" "$W/qemu-$1-$try.log"
        # The hang's cause is still unknown (it has stopped inside OVMF on a
        # fresh NVRAM and after "starting Boot0002"): QEMU logs CPU resets
        # and guest errors, and qmp_where.py follows the VM from its start
        # and reads where it is just before the limit.
        timeout "$limit" qemu-system-x86_64 -machine q35,accel=$accel -m 768 -smp 2 -no-reboot \
            -drive if=pflash,format=raw,unit=0,readonly=on,file="$code" \
            -drive if=pflash,format=raw,unit=1,file="$W/vars.fd" \
            -drive if=none,id=d0,file="$disk",format=raw -device ide-hd,drive=d0,bootindex=1 \
            -display none -serial file:"$W/boot-$1.log" -monitor none -net none \
            -qmp unix:"$W/qmp.sock",server=on,wait=off \
            -d cpu_reset,guest_errors -D "$W/qemu-$1-$try.log" &
        local qpid=$!
        python3 "$ROOT/tests/limine/qmp_where.py" "$W/qmp.sock" $((limit - 6)) >"$W/boot-$1-qmp-$try.txt" 2>&1 &
        local wpid=$!
        wait "$qpid" || rc=$?
        wait "$wpid" || true
        tr -d '\r' <"$W/boot-$1.log" >"$W/boot-$1.txt"
        # Neither the probe's line nor a panic: the boot did not happen,
        # whether QEMU hit the limit (rc 124) or left by itself (a reset
        # with -no-reboot). Never let such a boot count as a step.
        if ! grep -aqE '^PROBE-DONE|Kernel panic' "$W/boot-$1.txt"; then
            HANGS=$((HANGS + 1))
            echo "--- boot $1 did not boot (try $try, qemu exit $rc); again from the same NVRAM"
            grep -avE '^\s*$' "$W/boot-$1.txt" | tail -n 5 | cut -c1-200
            echo "--- QMP:"
            cut -c1-200 "$W/boot-$1-qmp-$try.txt" | head -n 80
            echo "--- QEMU log (resets, guest errors):"
            grep -av '^$' "$W/qemu-$1-$try.log" 2>/dev/null | grep -aE 'reset|error|RIP|EIP|CR0' | head -n 20 | cut -c1-200
            cp "$W/boot-$1.txt" "$W/boot-$1-hang-$try-serial.txt"
            cp "$W/qemu-$1-$try.log" "$W/boot-$1-hang-$try-qemu.txt" 2>/dev/null || true
            cp "$W/vars.fd" "$W/boot-$1-hang-$try-vars.fd"
            cp "$W/vars.pre" "$W/vars.fd"
            continue
        fi
        break
    done
    # What the firmware, Limine and the kernel said, for the CI log.
    echo "--- boot $1: $(wc -l <"$W/boot-$1.txt") lines, qemu exit $rc"
    grep -avE '^\s*$' "$W/boot-$1.txt" | tail -n 25 | cut -c1-200
}
line() { grep -m1 '^PROBE step=' "$W/boot-$1.txt" || true; }
field() { sed -n "s/.* $2=\([^ ]*\).*/\1/p" <<<"$(line "$1")"; }

say "Limine $LIMINE_VER, linux $kver, $accel"
boot 0
check "0: no variables boots entry 1 (Simurvan, not the collapsed directory)" [ "$(field 0 entry)" = probe-a ]
check "0: LoaderEntries lists every entry by Limine's identifier, the directory's children by their path" \
    [ "$(field 0 entries)" = "Simurvan,Advanced-options.Previous-kernel--A-,Advanced-options.New-kernel--trial-,Advanced-options.Not-a-kernel,Advanced-options.Broken-initramfs," ]
check "0: LoaderEntrySelected names Simurvan" [ "$(field 0 selected)" = Simurvan ]
boot 1
check "1: LoaderEntryDefault naming an entry in the directory is honoured (no default_entry)" [ "$(field 1 entry)" = probe-b ]
check "1: LoaderEntrySelected names it as LoaderEntryDefault did" [ "$(field 1 selected)" = "Advanced-options.Previous-kernel--A-" ]
boot 2
check "2: LoaderEntryOneShot naming the trial in the directory boots it" [ "$(field 2 entry)" = probe-c ]
check "2: Limine consumed the one-shot before the kernel started" [ "$(field 2 oneshot)" = none ]
check "2: LoaderEntrySelected names the entry booted" [ "$(field 2 selected)" = "Advanced-options.New-kernel--trial-" ]
boot trial
check "trial: the broken entry panics" grep -q 'Kernel panic' "$W/boot-trial.txt"
check "trial: nothing of the probe ran" bash -c "! grep -q '^PROBE step=' '$W/boot-trial.txt'"
boot 3
check "3: after the failed trial the default boots again" [ "$(field 3 entry)" = probe-b ]
check "3: the one-shot was consumed by the failed trial" [ "$(field 3 oneshot)" = none ]
boot 4
check "4: default deleted, entry 1 again" [ "$(field 4 entry)" = probe-a ]

# A one-shot entry whose kernel is not a kernel: what Limine does with it
# decides whether a trial of a corrupted vmlinuz comes back by itself.
# Its outcome is recorded, never retried; the next boot must be the
# default either way (the one-shot was consumed).
say "badkernel: one-shot Not a kernel, default Previous kernel (A)"
rm -f "$W/qmp.sock"
t0=$SECONDS rc=0
timeout 90 qemu-system-x86_64 -machine q35,accel=$accel -m 768 -smp 2 -no-reboot \
    -drive if=pflash,format=raw,unit=0,readonly=on,file="$code" \
    -drive if=pflash,format=raw,unit=1,file="$W/vars.fd" \
    -drive if=none,id=d0,file="$disk",format=raw -device ide-hd,drive=d0,bootindex=1 \
    -display none -serial file:"$W/boot-badkernel.log" -monitor none -net none \
    -qmp unix:"$W/qmp.sock",server=on,wait=off &
qpid=$!
for _ in $(seq 1 80); do kill -0 "$qpid" 2>/dev/null || break; sleep 1; done
if kill -0 "$qpid" 2>/dev/null; then
    python3 "$ROOT/tests/limine/qmp_screen.py" "$W/qmp.sock" "$W/boot-badkernel.ppm" || true
fi
wait "$qpid" || rc=$?
tr -d '\r' <"$W/boot-badkernel.log" >"$W/boot-badkernel.txt"
if ((rc == 124)); then
    echo "OBSERVED badkernel: Limine did not go on by itself; still waiting after 90 s (screen saved)"
else
    echo "OBSERVED badkernel: QEMU ended by itself after $((SECONDS - t0)) s (exit $rc)"
fi
grep -avE '^\s*$' "$W/boot-badkernel.txt" | tail -n 15 | cut -c1-200
check "badkernel: no kernel ran" bash -c "! grep -q '^PROBE step=' '$W/boot-badkernel.txt'"
boot 5
check "5: after the bad kernel's one-shot the default boots" [ "$(field 5 entry)" = probe-b ]
check "5: the one-shot was consumed" [ "$(field 5 oneshot)" = none ]
boot 6
check "6: a flat identifier (simurvan-previous-a) names nothing in the menu: entry 1 boots" [ "$(field 6 entry)" = probe-a ]

echo "hung boots retried: $HANGS"
steps_in_order() { local n; for n in 0 1 2 3 4 5 6; do [ "$(field "$n" step)" = "$n" ] || return 1; done; }
check "each boot ran its own step (no boot lost or repeated)" steps_in_order
for f in "$W"/boot-[0-9t]*.txt; do [[ $f == *-qmp-* || $f == *-hang-* ]] && continue; echo "--- $(basename "$f")"; grep -E '^PROBE|Kernel panic|limine|Limine' "$f" | head -5 || true; done
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
