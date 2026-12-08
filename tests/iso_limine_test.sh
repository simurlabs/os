#!/usr/bin/env bash
# iso/limine-iso.sh (ADR 0021, amendment of 2026-12-01): Limine in place of
# systemd-boot in a stand-in for mkarchiso's ISO tree and ESP image.
# Needs mtools and dosfstools; no root.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SWAP=$ROOT/iso/limine-iso.sh
export MTOOLS_SKIP_CHECK=1
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
refuse() { local name=$1; shift; if "$@" >/dev/null 2>&1; then bad "$name (was accepted)"; else ok; fi; }

for c in mkfs.fat mcopy mtype mmd mdir; do
    command -v "$c" >/dev/null || { echo "need $c (mtools, dosfstools)" >&2; exit 2; }
done

tmp=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$tmp"' EXIT
uuid=2026-12-01-05-00-00-00

# mkarchiso's output as it stands after its first pass.
setup() { # setup DIR [ia32]
    local d=$1 t=$1/iso e
    rm -rf -- "$d" && mkdir -p -- "$t/loader/entries" "$t/EFI/BOOT" "$t/arch/boot/x86_64" "$d/share"
    for e in "$ROOT"/iso/profile/efiboot/loader/entries/*.conf; do
        sed "s|%ARCHISO_UUID%|$uuid|g; s|%INSTALL_DIR%|arch|g; s|%KERNEL_PARAMS%||g; s|%ARCH%|x86_64|g" \
            "$e" >"$t/loader/entries/${e##*/}"
    done
    cp "$ROOT/iso/profile/efiboot/loader/loader.conf" "$t/loader/"
    printf 'systemd-boot x64\n' >"$t/EFI/BOOT/BOOTx64.EFI"  # archiso's spelling
    [[ ${2:-} == ia32 ]] && printf 'systemd-boot ia32\n' >"$t/EFI/BOOT/BOOTIA32.EFI"
    head -c 300000 /dev/urandom >"$t/arch/boot/x86_64/vmlinuz-linux"
    head -c 500000 /dev/urandom >"$t/arch/boot/x86_64/initramfs-linux.img"
    mkfs.fat -C -n ARCHISO_EFI "$d/efiboot.img" 16384 >/dev/null
    mcopy -s -i "$d/efiboot.img" "$t/EFI" "$t/loader" ::/
    mmd -i "$d/efiboot.img" ::/arch ::/arch/boot ::/arch/boot/x86_64
    mcopy -i "$d/efiboot.img" "$t/arch/boot/x86_64/vmlinuz-linux" "$t/arch/boot/x86_64/initramfs-linux.img" ::/arch/boot/x86_64/
    printf 'limine x64\n' >"$d/share/BOOTX64.EFI"
    printf 'limine ia32\n' >"$d/share/BOOTIA32.EFI"
}
run() { "$SWAP" "$1/iso" "$1/efiboot.img" "$1/share" "$ROOT/system/usr/share/simurvan/boot/limine.png"; }

d=$tmp/good
setup "$d" ia32
check "the swap succeeds" run "$d"
c=$d/iso/EFI/BOOT/limine.conf
check "limine.conf is in the tree" test -s "$c"
check "loader/ is gone from the tree" test ! -e "$d/iso/loader"
check "BOOTx64.EFI is Limine's BOOTX64.EFI" cmp -s "$d/iso/EFI/BOOT/BOOTx64.EFI" "$d/share/BOOTX64.EFI"
check "BOOTIA32.EFI is Limine's" cmp -s "$d/iso/EFI/BOOT/BOOTIA32.EFI" "$d/share/BOOTIA32.EFI"
check "the wallpaper is in the tree" cmp -s "$d/iso/limine/simurvan.png" "$ROOT/system/usr/share/simurvan/boot/limine.png"
check "no menu: one quiet second" bash -c "grep -qx 'timeout: 1' '$c' && grep -qx 'quiet: yes' '$c'"
check "two entries, Simurvan first" test "$(grep '^/' "$c" | paste -sd'|')" = '/Simurvan|/Simurvan, with a screen reader'
check "the main entry: kernel, initramfs, archiso's parameters, quiet splash" bash -c "
    awk '/^\/Simurvan\$/{f=1;next} /^\//{f=0} f' '$c' >'$tmp/main'
    grep -qx '    protocol: linux' '$tmp/main' &&
    grep -qx '    path: boot():/arch/boot/x86_64/vmlinuz-linux' '$tmp/main' &&
    grep -qx '    module_path: boot():/arch/boot/x86_64/initramfs-linux.img' '$tmp/main' &&
    grep -qx '    cmdline: archisobasedir=arch archisosearchuuid=$uuid fbcon=nodefer quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36' '$tmp/main'"
check "the speech entry: accessibility, no splash" bash -c "
    awk '/^\/Simurvan, with a screen reader\$/{f=1;next} /^\//{f=0} f' '$c' | grep -q 'cmdline: .*accessibility=on' &&
    ! awk '/^\/Simurvan, with a screen reader\$/{f=1;next} /^\//{f=0} f' '$c' | grep -q splash"
check "no placeholder left" bash -c "! grep -q '%' '$c'"
check "nothing names Arch" bash -c "! grep -qiE 'arch ?linux' '$c'"
# The same entries for GRUB-based USB tools (Ventoy's GRUB2 mode and its
# fallback, loopback.cfg).
g=$d/iso/boot/grub/grub.cfg
check "grub.cfg is in the tree" test -s "$g"
check "loopback.cfg is grub.cfg" cmp -s "$g" "$d/iso/boot/grub/loopback.cfg"
check "grub.cfg: two entries, Simurvan first" test "$(sed -n 's/^menuentry "\(.*\)" {$/\1/p' "$g" | paste -sd'|')" = 'Simurvan|Simurvan, with a screen reader'
check "grub.cfg: the main entry's kernel, options and initramfs" bash -c "
    awk '/^menuentry \"Simurvan\" \{/{f=1;next} /^\}/{f=0} f' '$g' >'$tmp/gmain'
    grep -qx '    linux /arch/boot/x86_64/vmlinuz-linux archisobasedir=arch archisosearchuuid=$uuid fbcon=nodefer quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36' '$tmp/gmain' &&
    grep -qx '    initrd /arch/boot/x86_64/initramfs-linux.img' '$tmp/gmain'"
# The ESP image firmware starts holds the same.
for f in EFI/BOOT/BOOTx64.EFI EFI/BOOT/BOOTIA32.EFI EFI/BOOT/limine.conf limine/simurvan.png; do
    check "ESP image: $f as in the tree" bash -c "mtype -i '$d/efiboot.img' '::/$f' | cmp -s - '$d/iso/$f'"
done
check "ESP image: loader/ removed" bash -c "! mdir -i '$d/efiboot.img' ::/loader"
check "ESP image: the kernel is still there" bash -c "mtype -i '$d/efiboot.img' ::/arch/boot/x86_64/vmlinuz-linux | cmp -s - '$d/iso/arch/boot/x86_64/vmlinuz-linux'"
# The look is the installed system's (crates/simurvan-system/src/limine.rs LOOK).
look=$(python3 - "$ROOT/crates/simurvan-system/src/limine.rs" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
block = s[s.index("pub const LOOK"):]
block = block[:block.index("];")]
for k, v in re.findall(r'\(\s*"([a-z_]+)",\s*"([^"]*)",?\s*\)', block):
    print(f"{k}: {v}")
PY
)
printf '%s\n' "$look" >"$tmp/look"
sed -n '/^interface_branding:/,/^terse:/p' "$c" >"$tmp/look-iso"
check "limine.rs has 12 look options" test "$(wc -l <"$tmp/look")" -eq 12
check "the ISO's look is limine.rs's" cmp -s "$tmp/look" "$tmp/look-iso"
# The ISO E2E adds its options to the Simurvan entry in the ESP
# (tests/e2e/iso-esp.sh); here on the image itself.
# shellcheck source=tests/e2e/iso-esp.sh
source "$ROOT/tests/e2e/iso-esp.sh"
esp_of() { printf '%s' "$1"; }
check "esp_add_options edits the Simurvan entry" esp_add_options "$d/efiboot.img" "script=http://x/live.sh console=ttyS0,115200"
mtype -i "$d/efiboot.img" ::/EFI/BOOT/limine.conf >"$tmp/edited"
check "…its cmdline ends with the test's words" grep -qx '    cmdline: archisobasedir=arch .* vt.default_blu=36 script=http://x/live.sh console=ttyS0,115200' "$tmp/edited"
check "…and the speech entry is untouched" test "$(grep -c 'script=' "$tmp/edited")" -eq 1
check "…nothing else changed" bash -c "diff '$c' '$tmp/edited' | grep -c '^[<>]' | grep -qx 2"

# Refusals: nothing half-done is accepted.
d=$tmp/noia32
setup "$d" ia32 && rm -f "$d/share/BOOTIA32.EFI"
refuse "the ISO has BOOTIA32.EFI but Limine none" run "$d"
check "…and the tree's loader is left alone" test -d "$d/iso/loader"
d=$tmp/placeholder
setup "$d" && sed -i 's/archisosearchuuid=[^ ]*/archisosearchuuid=%ARCHISO_UUID%/' "$d/iso/loader/entries/01-simurvan.conf"
refuse "an entry with a placeholder left" run "$d"
d=$tmp/nokernel
setup "$d" && rm -f "$d/iso/arch/boot/x86_64/vmlinuz-linux"
refuse "an entry whose kernel is missing" run "$d"
d=$tmp/slash
setup "$d" && sed -i 's/^title .*/title Simurvan\/test/' "$d/iso/loader/entries/01-simurvan.conf"
refuse "a title with a slash" run "$d"
d=$tmp/nowall
setup "$d"
refuse "no wallpaper" "$SWAP" "$d/iso" "$d/efiboot.img" "$d/share" "$d/none.png"

printf 'iso_limine_test: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
