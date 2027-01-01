#!/usr/bin/env bash
# ADR 0408: the initramfs carries a hardware database without the name
# tables. mkinitcpio's systemd hook copies the machine's whole hwdb.bin
# into every boot image, though nothing the initramfs does
# reads the vendor and model names that fill most of it (the 20-*.hwdb
# sources: USB, PCI, OUI, ACPI, Bluetooth and SDIO names, the rest of 20-*
# classes alike). simurvan-hwdb, run after it, builds one from every other
# table (the keyboard's keys, input devices, TPM, block devices, sensors,
# the machine's own /etc/udev/hwdb.d) and puts it in the image's place.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
HOOK=$ROOT/system/etc/initcpio/install/simurvan-hwdb
PASS=0 FAIL=0
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT

# A stand-in machine: its hwdb sources, its image, a systemd-hwdb that
# writes, as the compiled database, the names of the sources it was given.
mkdir -p "$w/usr" "$w/etc" "$w/bin"
for f in 20-OUI 20-pci-vendor-model 20-usb-vendor-model 20-net-ifname 60-keyboard 60-input-id 60-tpm2 70-mouse; do
    printf '# %s\n' "$f" >"$w/usr/$f.hwdb"
done
printf '# mine\n' >"$w/etc/61-my-keyboard.hwdb"
cat >"$w/bin/systemd-hwdb" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >"$STUB_ARGS"
[ "${STUB_FAIL:-0}" = 1 ] && exit 1
root=${1#--root=}
mkdir -p "$root/usr/lib/udev"
(cd "$root" && find usr/lib/udev/hwdb.d etc/udev/hwdb.d -name '*.hwdb' | sort) >"$root/usr/lib/udev/hwdb.bin"
SH
chmod +x "$w/bin/systemd-hwdb"
# image DIR...: a BUILDROOT holding the full database at each DIR, then
# the hook run there with a stand-in add_file that copies like mkinitcpio's.
image() {
    local b=$w/image d
    rm -rf -- "$b" "$b.added"
    for d in "$@"; do mkdir -p "$b${d%/*}" && printf 'full\n' >"$b$d"; done
    BUILDROOT=$b SIMURVAN_HWDB_USR=$w/usr SIMURVAN_HWDB_ETC=$w/etc STUB_ARGS=$w/args PATH="$w/bin:$PATH" bash -c '
        add_file() { mkdir -p "$BUILDROOT${2%/*}" && cp -- "$1" "$BUILDROOT$2"; echo "$2" >>"$BUILDROOT.added"; }
        . "$1"; build' _ "$HOOK"
}

image /usr/lib/udev/hwdb.bin
B=$w/image
ok "the image's database is rebuilt without the name tables" bash -c '! grep -q "/20-" "$1"' _ "$B/usr/lib/udev/hwdb.bin"
ok "... from every other table of the machine's" bash -c 'for t in 60-keyboard 60-input-id 60-tpm2 70-mouse; do grep -qx "usr/lib/udev/hwdb.d/$t.hwdb" "$1" || exit 1; done' _ "$B/usr/lib/udev/hwdb.bin"
ok "... and the machine's own (/etc/udev/hwdb.d)" grep -qx 'etc/udev/hwdb.d/61-my-keyboard.hwdb' "$B/usr/lib/udev/hwdb.bin"
ok "... compiled by systemd-hwdb into /usr of a root of its own" grep -qE '^--root=[^ ]+ --usr update$' "$w/args"
ok "only the database the image already holds is replaced" bash -c '[[ $(cat "$1") == /usr/lib/udev/hwdb.bin && ! -e "$2" ]]' _ "$B.added" "$B/etc/udev/hwdb.bin"
image /usr/lib/udev/hwdb.bin /etc/udev/hwdb.bin
ok "an /etc database in the image (read first by udev) is replaced too" bash -c '! grep -qx full "$1" && ! grep -qx full "$2"' _ "$B/usr/lib/udev/hwdb.bin" "$B/etc/udev/hwdb.bin"
image
ok "no database in the image: none added" bash -c '[[ ! -e "$1.added" && -z $(find "$1" -type f 2>/dev/null) ]]' _ "$B"
STUB_FAIL=1 image /usr/lib/udev/hwdb.bin
ok "systemd-hwdb failing leaves the full database, never none" bash -c '[[ $(cat "$1") == full && ! -e "$2" ]]' _ "$B/usr/lib/udev/hwdb.bin" "$B.added"
ok "it leaves no temporary root behind" bash -c '! grep -q "^--root=" "$1" || [[ ! -e $(sed -n "s/^--root=\([^ ]*\) .*/\1/p" "$1") ]]' _ "$w/args"
ok "mkinitcpio runs it after the systemd hook (a drop-in read after simurvan.conf)" \
    grep -qx 'HOOKS+=(simurvan-hwdb)' "$ROOT/system/etc/mkinitcpio.conf.d/zz-simurvan-hwdb.conf"
ok "the login bench says the boot image's size and the initramfs' times" bash -c 'grep -qF "k_initrd=\$(ms \"\$initrd\") k_root=\$(ms \"\$root\") initramfs_kb=\$image_kb" "$1" && for k in k_initrd k_root initramfs_kb; do grep -qF "(\"$k\"," "$2" || exit 1; done' _ "$ROOT/tests/e2e/bench-guest.sh" "$ROOT/tests/e2e/bench_stats.py"
ok "the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0408-the-initramfs-hwdb-has-no-name-tables.md" ]] && grep -qF "0408-the-initramfs-hwdb-has-no-name-tables.md" "$1/docs/adr/README.md"' _ "$ROOT"
printf 'initramfs hwdb: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
