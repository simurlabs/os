#!/usr/bin/env bash
# iso/limine-iso.sh (ADR 0021, amendment of 2026-12-01): Limine in place of
# systemd-boot in a stand-in for mkarchiso's ISO tree and ESP image, with
# its hash chain (ADR 0147): every file the config names pinned by its
# BLAKE2b, the config's BLAKE2b enrolled in the binaries.
# Needs mtools, dosfstools and b2sum; no root.
#
# The stand-in binaries carry Limine's config-hash marker and a stand-in
# `limine` does its enroll-config (tests/e2e/iso-esp.sh's esp_enroll). With
# LIMINE_TEST_SHARE=DIR (a limine package's usr/share/limine) and
# LIMINE_TEST_PROGRAM=PATH (its limine, or one built from the same
# source), the real binaries and program are used as well, and esp_enroll
# is held to the program byte for byte.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SWAP=$ROOT/iso/limine-iso.sh
export MTOOLS_SKIP_CHECK=1
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
refuse() { local name=$1; shift; if "$@" >/dev/null 2>&1; then bad "$name (was accepted)"; else ok; fi; }

for c in mkfs.fat mcopy mtype mmd mdir b2sum; do
    command -v "$c" >/dev/null || { echo "need $c (mtools, dosfstools, coreutils)" >&2; exit 2; }
done

tmp=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$tmp"' EXIT
uuid=2026-12-01-05-00-00-00
# shellcheck source=tests/e2e/iso-esp.sh
source "$ROOT/tests/e2e/iso-esp.sh"
esp_of() { printf '%s' "$1"; }  # the tests edit the image itself
zeros=$LIMINE_B2_NONE

# A stand-in for the pinned `limine` program: only enroll-config.
cat >"$tmp/limine" <<STUB
#!/usr/bin/env bash
set -euo pipefail
source '$ROOT/tests/e2e/iso-esp.sh'
[[ \$1 == enroll-config && \$2 == --quiet ]] || exit 9
esp_enroll "\$3" "\$4"
STUB
chmod 755 "$tmp/limine"
PROG=$tmp/limine
# A stand-in binary: its name, then Limine's marker with nothing enrolled.
fake_bin() { printf '%s\n%s%s\ntail of %s\n' "$2" "$LIMINE_B2_MARK" "$zeros" "$2" >"$1"; }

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
    if [[ -n ${LIMINE_TEST_SHARE:-} ]]; then
        cp "$LIMINE_TEST_SHARE/BOOTX64.EFI" "$LIMINE_TEST_SHARE/BOOTIA32.EFI" "$d/share/"
    else
        fake_bin "$d/share/BOOTX64.EFI" 'limine x64'
        fake_bin "$d/share/BOOTIA32.EFI" 'limine ia32'
    fi
}
WALL=$ROOT/system/usr/share/simurvan/boot/limine.png
run() { "$SWAP" "$1/iso" "$1/efiboot.img" "$1/share" "$WALL" "${2:-$PROG}"; }
[[ -z ${LIMINE_TEST_PROGRAM:-} ]] || PROG=$LIMINE_TEST_PROGRAM

d=$tmp/good
setup "$d" ia32
check "the swap succeeds" run "$d"
c=$d/iso/EFI/BOOT/limine.conf
check "limine.conf is in the tree" test -s "$c"
check "loader/ is gone from the tree" test ! -e "$d/iso/loader"
check "BOOTx64.EFI is Limine's BOOTX64.EFI but for the enrolled hash" limine_same_but_enrolled "$d/iso/EFI/BOOT/BOOTx64.EFI" "$d/share/BOOTX64.EFI"
check "BOOTIA32.EFI is Limine's but for the enrolled hash" limine_same_but_enrolled "$d/iso/EFI/BOOT/BOOTIA32.EFI" "$d/share/BOOTIA32.EFI"
check "the package's binaries are left as they were" test "$(limine_enrolled "$d/share/BOOTX64.EFI")" = "$zeros"
# The hash chain (ADR 0147).
cb2=$(limine_b2 "$c")
for b in BOOTx64.EFI BOOTIA32.EFI; do
    check "$b holds limine.conf's BLAKE2b" test "$(limine_enrolled "$d/iso/EFI/BOOT/$b")" = "$cb2"
    check "ESP image: $b holds limine.conf's BLAKE2b" bash -c "mtype -i '$d/efiboot.img' '::/EFI/BOOT/$b' >'$tmp/esp.efi' && source '$ROOT/iso/limine-hash.sh' && test \"\$(limine_enrolled '$tmp/esp.efi')\" = '$cb2'"
done
check "every path, module_path and the wallpaper are pinned, each by its file's BLAKE2b" limine_conf_pinned "$c" "$d/iso"
check "…five of them (two kernels, two initramfs, the wallpaper)" test "$(limine_conf_pinned "$c" "$d/iso")" -eq 5
check "…and no path line goes without a #hash" bash -c "! grep -E '^[[:space:]]*(path|module_path|wallpaper):' '$c' | grep -v '#[0-9a-f]\{128\}\$'"
check "the wallpaper's hash is the committed wallpaper's" grep -qx "wallpaper: boot():/limine/simurvan.png#$(b2sum "$WALL" | cut -d' ' -f1)" "$c"
check "the menu's editor stays on with the hash enrolled (nomodeset at the menu)" grep -qx 'editor_enabled: yes' "$c"
check "a config hash mismatch is never turned into a warning" bash -c "! grep -q 'hash_mismatch_panic' '$c'"
# What Limine refuses on a medium changed after the build.
cp -r "$d/iso" "$tmp/tampered"
printf 'x' >>"$tmp/tampered/arch/boot/x86_64/vmlinuz-linux"
refuse "a kernel changed after the build no longer matches its pinned hash" limine_conf_pinned "$tmp/tampered/EFI/BOOT/limine.conf" "$tmp/tampered"
cp "$d/iso/arch/boot/x86_64/vmlinuz-linux" "$tmp/tampered/arch/boot/x86_64/vmlinuz-linux"
head -c 1000 /dev/urandom >"$tmp/tampered/arch/boot/x86_64/initramfs-linux.img"
refuse "an initramfs swapped after the build no longer matches" limine_conf_pinned "$tmp/tampered/EFI/BOOT/limine.conf" "$tmp/tampered"
cp "$d/iso/arch/boot/x86_64/initramfs-linux.img" "$tmp/tampered/arch/boot/x86_64/initramfs-linux.img"
check "…put back, it matches again" limine_conf_pinned "$tmp/tampered/EFI/BOOT/limine.conf" "$tmp/tampered"
sed -i 's/ quiet splash / quiet splash init=\/bin\/sh /' "$tmp/tampered/EFI/BOOT/limine.conf"
check "a config edited after the build no longer hashes to the enrolled BLAKE2b" \
    test "$(limine_b2 "$tmp/tampered/EFI/BOOT/limine.conf")" != "$(limine_enrolled "$tmp/tampered/EFI/BOOT/BOOTx64.EFI")"
sed -i 's/#[0-9a-f]\{128\}$//' "$tmp/tampered/EFI/BOOT/limine.conf"
refuse "a config with its hashes taken off is not pinned" limine_conf_pinned "$tmp/tampered/EFI/BOOT/limine.conf" "$tmp/tampered"
rm -rf -- "$tmp/tampered"
check "the wallpaper is in the tree" cmp -s "$d/iso/limine/simurvan.png" "$ROOT/system/usr/share/simurvan/boot/limine.png"
check "no menu: one quiet second" bash -c "grep -qx 'timeout: 1' '$c' && grep -qx 'quiet: yes' '$c'"
check "two entries, Simurvan first" test "$(grep '^/' "$c" | paste -sd'|')" = '/Simurvan|/Simurvan, with a screen reader'
check "the main entry: kernel, initramfs, archiso's parameters, quiet splash" bash -c "
    awk '/^\/Simurvan\$/{f=1;next} /^\//{f=0} f' '$c' >'$tmp/main'
    grep -qx '    protocol: linux' '$tmp/main' &&
    grep -qx '    path: boot():/arch/boot/x86_64/vmlinuz-linux#$(b2sum "$d/iso/arch/boot/x86_64/vmlinuz-linux" | cut -d' ' -f1)' '$tmp/main' &&
    grep -qx '    module_path: boot():/arch/boot/x86_64/initramfs-linux.img#$(b2sum "$d/iso/arch/boot/x86_64/initramfs-linux.img" | cut -d' ' -f1)' '$tmp/main' &&
    grep -qx '    cmdline: archisobasedir=arch archisosearchuuid=$uuid quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36' '$tmp/main'"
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
    grep -qx '    linux /arch/boot/x86_64/vmlinuz-linux archisobasedir=arch archisosearchuuid=$uuid quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36' '$tmp/gmain' &&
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
    print(f"{k}: {v}".rstrip())
PY
)
printf '%s\n' "$look" >"$tmp/look"
sed -n '/^interface_branding:/,/^terse:/p' "$c" | sed 's/^\(wallpaper: .*\)#[0-9a-f]\{128\}$/\1/' >"$tmp/look-iso"
check "limine.rs has 14 look options" test "$(wc -l <"$tmp/look")" -eq 14
check "the ISO's look is limine.rs's" cmp -s "$tmp/look" "$tmp/look-iso"
check "the menu names no Limine version: the branding is set, empty (ADR 0176)" grep -qx 'interface_branding:' "$c"
check "the menu is the boot screen's night" grep -qx 'backdrop: 1A1D24' "$c"
# The ISO E2E adds its options to the Simurvan entry in the ESP
# (tests/e2e/iso-esp.sh); here on the image itself.
digest=$(printf 'fixture bytes' | sha256sum)
digest=${digest%% *}
check "esp_add_options edits the Simurvan entry" esp_add_options "$d/efiboot.img" "script=http://x/live.sh script_sha256=$digest console=ttyS0,115200"
mtype -i "$d/efiboot.img" ::/EFI/BOOT/limine.conf >"$tmp/edited"
check "…its cmdline ends with the test's words" grep -qx "    cmdline: archisobasedir=arch .* vt.default_blu=36 script=http://x/live.sh script_sha256=$digest console=ttyS0,115200" "$tmp/edited"
check "…and the speech entry is untouched" test "$(grep -c 'script=' "$tmp/edited")" -eq 1
check "…nothing else changed" bash -c "diff '$c' '$tmp/edited' | grep -c '^[<>]' | grep -qx 2"
eb2=$(limine_b2 "$tmp/edited")
for b in BOOTx64.EFI BOOTIA32.EFI; do
    mtype -i "$d/efiboot.img" "::/EFI/BOOT/$b" >"$tmp/esp.efi"
    check "…the ESP's $b is enrolled again with the edited config's BLAKE2b" test "$(limine_enrolled "$tmp/esp.efi")" = "$eb2"
    check "…and is otherwise still Limine's" limine_same_but_enrolled "$tmp/esp.efi" "$d/share/${b^^}"
done
check "…the edited config still pins every file" limine_conf_pinned "$tmp/edited" "$d/iso"
check "…the tree's binary keeps the build's hash (the manifest's copy)" test "$(limine_enrolled "$d/iso/EFI/BOOT/BOOTx64.EFI")" = "$cb2"
# esp_enroll writes what limine enroll-config writes.
cp "$d/share/BOOTX64.EFI" "$tmp/a.efi"
check "esp_enroll enrolls a hash" esp_enroll "$tmp/a.efi" "$cb2"
check "…which limine_enrolled reads back" test "$(limine_enrolled "$tmp/a.efi")" = "$cb2"
check "…and nothing else of the binary changes" limine_same_but_enrolled "$tmp/a.efi" "$d/share/BOOTX64.EFI"
check "…enrolled again over it" bash -c "source '$ROOT/tests/e2e/iso-esp.sh' && esp_enroll '$tmp/a.efi' '$eb2' && test \"\$(limine_enrolled '$tmp/a.efi')\" = '$eb2'"
refuse "esp_enroll refuses what is not a BLAKE2b" esp_enroll "$tmp/a.efi" abc
printf 'no marker\n' >"$tmp/nomark.efi"
refuse "esp_enroll refuses a binary without the marker" esp_enroll "$tmp/nomark.efi" "$cb2"
{ cat "$d/share/BOOTX64.EFI"; cat "$d/share/BOOTX64.EFI"; } >"$tmp/twice.efi"
refuse "a binary with the marker twice is not read" limine_enrolled "$tmp/twice.efi"
if [[ -n ${LIMINE_TEST_PROGRAM:-} ]]; then
    cp "$d/share/BOOTX64.EFI" "$tmp/b.efi"
    "$LIMINE_TEST_PROGRAM" enroll-config --quiet "$tmp/b.efi" "$cb2"
    cp "$d/share/BOOTX64.EFI" "$tmp/a2.efi" && esp_enroll "$tmp/a2.efi" "$cb2"
    check "esp_enroll and limine enroll-config write the same bytes" cmp -s "$tmp/a2.efi" "$tmp/b.efi"
    "$LIMINE_TEST_PROGRAM" enroll-config --quiet --reset "$tmp/b.efi"
    check "limine enroll-config --reset gives the package's binary back" cmp -s "$tmp/b.efi" "$d/share/BOOTX64.EFI"
fi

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
refuse "no wallpaper" "$SWAP" "$d/iso" "$d/efiboot.img" "$d/share" "$d/none.png" "$PROG"
d=$tmp/noprog
setup "$d"
refuse "no limine program" run "$d" "$d/none"
refuse "the old four arguments" "$SWAP" "$d/iso" "$d/efiboot.img" "$d/share" "$WALL"
check "…and the tree's loader is left alone" test -d "$d/iso/loader"
d=$tmp/nomark
setup "$d" && printf 'not limine\n' >"$d/share/BOOTX64.EFI"
refuse "a Limine binary without the config-hash marker" run "$d"
check "…and the tree's loader is left alone" test -d "$d/iso/loader"
d=$tmp/already
setup "$d" && esp_enroll "$d/share/BOOTX64.EFI" "$(printf '%0128d' 1)"
refuse "a Limine binary with a hash enrolled already" run "$d"
d=$tmp/progfails
setup "$d" && printf '#!/bin/sh\nexit 1\n' >"$d/fail" && chmod 755 "$d/fail"
refuse "enroll-config failing" run "$d" "$d/fail"
check "…and the tree's loader is left alone" test -d "$d/iso/loader"
d=$tmp/progwrong
# shellcheck disable=SC2016  # the stand-in's own $3
setup "$d" && printf '#!/bin/sh\nprintf X >>"$3"\n' >"$d/wrong" && chmod 755 "$d/wrong"
refuse "an enroll-config that enrolls nothing (and changes more)" run "$d" "$d/wrong"
d=$tmp/progmore
setup "$d" && cat >"$d/more" <<MORE
#!/usr/bin/env bash
source '$ROOT/tests/e2e/iso-esp.sh'
esp_enroll "\$3" "\$4" && printf 'X' | dd of="\$3" bs=1 seek=0 conv=notrunc status=none
MORE
chmod 755 "$d/more"
refuse "an enroll-config that changes more than the hash" run "$d" "$d/more"
d=$tmp/espkernel
setup "$d" && printf 'other kernel\n' >"$tmp/k" && mcopy -o -i "$d/efiboot.img" "$tmp/k" ::/arch/boot/x86_64/vmlinuz-linux
refuse "an ESP image whose kernel is not the tree's (its hash is the tree's)" run "$d"
d=$tmp/espinitrd
setup "$d" && mcopy -o -i "$d/efiboot.img" "$tmp/k" ::/arch/boot/x86_64/initramfs-linux.img
refuse "an ESP image whose initramfs is not the tree's" run "$d"

printf 'iso_limine_test: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
