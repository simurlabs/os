#!/usr/bin/env bash
# packaging/hardware-coverage.sh (ADR 0044) on a copy of packaging/, against
# a file:// archive with made-up databases and a made-up linux whose modules
# are built here (gcc: an object with a .modinfo section is all depmod and
# modinfo read). No root, no network. The real data is tested by cargo test
# (crates/simurvan-install-core/src/hardware_coverage.rs).
# Needs bash, gcc, zstd, tar, kmod (depmod, modinfo), python3, curl.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PATH=$PATH:/usr/sbin:/sbin
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, saying pattern
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
has() { grep -qxF -- "$1" "$2"; }
hasnt() { ! grep -qxF -- "$1" "$2"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
DAY=2026/11/29
KVER=9.9.9-test1-1
A=$work/archive/$DAY

# ---------------------------------------------------------- the kernel
# module NAME DIR MODINFO...: kernel/DIR/NAME.ko.zst with those entries.
mods=$work/pkg/usr/lib/modules/$KVER
module() {
    local name=$1 dir=$2 c=$work/src/$1.c
    shift 2
    mkdir -p "$work/src" "$mods/kernel/$dir"
    {
        printf '%s\n' "${EXTRA:-}"
        printf '__attribute__((section(".modinfo"), used, aligned(1))) static const char m[] = "license=GPL'
        printf '\\0%s' "$@"
        printf '\\0";\n'
    } >"$c"
    gcc -c -o "$work/src/$name.ko" "$c" && zstd -qf "$work/src/$name.ko" -o "$mods/kernel/$dir/$name.ko.zst"
}
module i915 drivers/gpu/drm/i915 \
    'alias=pci:v00008086d00007D67sv*sd*bc03sc*i*' 'alias=pci:v00008086d00007D67sv00001028sd*bc03sc*i*' \
    'firmware=i915/test_dmc.bin' 'firmware=i915/gone.bin'
module bochs drivers/gpu/drm/tiny 'alias=pci:v00001234d00001111sv*sd*bc*sc*i*'
module drm_helper drivers/gpu/drm 'firmware=never/read.bin'
module thunderbolt drivers/thunderbolt 'alias=pci:v*d*sv*sd*bc0Csc03i40*' 'alias=pci:v00008086d00001513sv00002222sd00001111bc08sc80i00*'
# A Wi-Fi driver whose firmware is named by a module it needs (as ath12k's
# is by ath12k), with an older firmware API than it asks for.
EXTRA='int fake_core_init(void) { return 1; }
__attribute__((section("__ksymtab_strings"), used, aligned(1))) static const char ks[] = "fake_core_init";' \
    module fakecore net/wireless 'firmware=regulatory.db' 'firmware=fake/WCN0000/*'
EXTRA='extern int fake_core_init(void); int probe(void) { return fake_core_init(); }' \
    module fakewifi drivers/net/wireless/fake 'alias=pci:v000017CBd00001107sv*sd*bc*sc*i*' \
    'firmware=iwlwifi-so-a0-gf-a0-c99.ucode' 'firmware=mrvl/pcie8897_uapsta.bin'
# Broadcom's chips behind a bus (ADR 0068): bcma takes one id on some
# boards only, another on every board, one on some boards and on all; the
# core drivers have no PCI id and are read for their firmware.
module bcma drivers/bcma \
    'alias=pci:v000014E4d00004365sv00001028sd00000016bc*sc*i*' 'alias=pci:v000014E4d00004365sv0000103Csd0000804Abc*sc*i*' \
    'alias=pci:v000014E4d000043A0sv*sd*bc*sc*i*' \
    'alias=pci:v000014E4d00004331sv000014E4sd*bc*sc*i*' 'alias=pci:v000014E4d00004331sv*sd*bc*sc*i*'
module brcmsmac drivers/net/wireless/broadcom/brcm80211/brcmsmac 'firmware=brcm/bcm43xx-0.fw'
module b43 drivers/net/wireless/broadcom/b43 'firmware=b43/ucode5.fw'
module b43legacy drivers/net/wireless/broadcom/b43legacy 'firmware=b43legacy/ucode4.fw'
module btusb drivers/bluetooth 'alias=usb:v8087p0036d*dc*dsc*dp*ic*isc*ip*in*' 'firmware=intel/ibt-0040-0041.sfi'
# Outside every directory of scope.conf: never read.
module e1000e drivers/net/ethernet/intel/e1000e 'alias=pci:v00008086d000010D3sv*sd*bc*sc*i*'
# A built-in Wi-Fi driver: its alias and firmware come from the kernel image.
printf 'kernel/drivers/net/wireless/built/builtwifi.ko\n' >"$mods/modules.builtin"
printf 'builtwifi.alias=pci:v000010ECd00008922sv*sd*bc*sc*i*\0builtwifi.firmware=rtw89/rtw8922a_fw.bin\0' >"$mods/modules.builtin.modinfo"
printf '7.3' >"$mods/pkgbase"
tar --zstd -cf "$work/linux.pkg" -C "$work/pkg" usr || exit 1
SUM=$(sha256sum "$work/linux.pkg" | cut -d' ' -f1)

# ------------------------------------------------------ Broadcom's wl
# wl_pkg [IDS] [SHAPE]: a broadcom-wl-dkms package as Arch ships it, its
# wlc_hybrid.o_shipped an x86-64 object whose wlc_chipmatch is the
# function broadcom-wl-ids.py reads (vendor test, table by an R_X86_64_32S
# relocation into .rodata, its length by `cmp rax, imm32`), with device ids
# IDS (hex, space separated). SHAPE `twolen` gives the function a second
# `cmp rax, imm32`; `filter` changes wl_pci_probe's filter in the source.
WL_VER=6.30.223.271-99
# wl lists dozens; hardware-coverage.py refuses fewer than 20. Not sorted
# here, so the output's order is the script's.
WL_IDS="4727 43a0 4365 4311 4312 4313 4315 4318 4319 431a 431b 431c 431d 4320 4321 4324 4325 4328 4329 432a 432b 432c"
wl_pkg() {
    local ids=${1:-$WL_IDS} shape=${2:-} d=$work/wlpkg
    local o=$d/usr/lib/broadcom-wl-dkms/wlc_hybrid.o_shipped
    rm -rf "$d" && mkdir -p "$d/usr/lib/broadcom-wl-dkms" "$d/usr/src/broadcom-wl-6.30.223.271/src/wl/sys"
    # The object is written byte by byte (the machine running this need
    # not be x86-64, nor have an x86-64 assembler).
    local idl
    read -ra idl <<<"$ids"
    python3 - "$o" "$shape" "${idl[@]}" <<'PY' || return 1
import struct, sys
out, shape, ids = sys.argv[1], sys.argv[2], [int(x, 16) for x in sys.argv[3:]]
table = struct.pack("<Q", 0) + b"".join(struct.pack("<H", i) for i in ids)
pre = bytes.fromhex("6681ffe414") + b"\x75\x00" + bytes.fromhex("31c0")  # cmp di,0x14e4; jne no; xor eax,eax
loop = bytes.fromhex("663bb0") + b"\0\0\0\0"                         # cmp si,[rax+table]
loop += b"\x74\x00" + bytes.fromhex("4883c002")                         # je yes; add rax,2
loop += b"\x48\x3d" + struct.pack("<I", 2 * len(ids)) + b"\x75\x00"      # cmp rax,LEN; jne next
extra = (b"\x48\x3d" + struct.pack("<I", 4)) if shape == "twolen" else b""
no, yes = bytes.fromhex("31c0c3"), bytes.fromhex("b801000000c3")
fn = bytearray(pre + loop + extra + no + yes)
o_loop, o_no = len(pre), len(pre) + len(loop) + len(extra)
o_yes = o_no + len(no)
fn[6] = o_no - 7                                   # jne no
fn[o_loop + 8] = o_yes - (o_loop + 9)              # je yes
fn[o_loop + len(loop) - 1] = (o_loop - (o_loop + len(loop))) & 0xFF  # jne next
text = b"\xc3" + bytes(fn)                         # other: ret; then wlc_chipmatch
strtab = b"\0other\0wlc_chipmatch\0"
shstr = b"\0.text\0.rodata\0.symtab\0.strtab\0.rela.text\0.shstrtab\0"
sym = lambda name, info, shndx, value, size: struct.pack("<IBBHQQ", name, info, 0, shndx, value, size)
symtab = sym(0, 0, 0, 0, 0) + sym(0, 3, 2, 0, 0) + sym(1, 0x10, 1, 0, 1) + sym(7, 0x12, 1, 1, len(fn))
rela = struct.pack("<QQq", 1 + o_loop + 3, (1 << 32) | 11, 8)  # R_X86_64_32S, .rodata + 8
body, offs = b"", []
for part in (text, table, symtab, strtab, rela, shstr):
    body += b"\0" * (-(64 + len(body)) % 8)
    offs.append(64 + len(body))
    body += part
shoff = 64 + len(body) + (-(64 + len(body)) % 8)
body += b"\0" * (shoff - 64 - len(body))
sh = lambda n, t, fl, off, size, link=0, info=0, al=1, ent=0: struct.pack("<IIQQQQIIQQ", n, t, fl, 0, off, size, link, info, al, ent)
heads = sh(0, 0, 0, 0, 0)
heads += sh(1, 1, 6, offs[0], len(text), al=16)
heads += sh(7, 1, 2, offs[1], len(table), al=8)
heads += sh(15, 2, 0, offs[2], len(symtab), link=4, info=3, al=8, ent=24)
heads += sh(23, 3, 0, offs[3], len(strtab))
heads += sh(31, 4, 0x40, offs[4], len(rela), link=3, info=1, al=8, ent=24)
heads += sh(42, 3, 0, offs[5], len(shstr))
ehdr = b"\x7fELF\x02\x01\x01" + b"\0" * 9 + struct.pack("<HHIQQQIHHHHHH", 1, 62, 1, 0, 0, shoff, 0, 64, 0, 0, 64, 7, 6)
open(out, "wb").write(ehdr + body + heads)
PY
    local filter='(pdev->vendor != PCI_VENDOR_ID_BROADCOM) ||
	    (((pdev->device & 0xff00) != 0x4300) &&
	    (pdev->device != 0x576) &&
	     ((pdev->device & 0xff00) != 0x4700) &&
	    ((pdev->device < 43000) || (pdev->device > 43999))))'
    [[ $shape == filter ]] && filter=${filter//0x4700/0x4800}
    cat >"$d/usr/src/broadcom-wl-6.30.223.271/src/wl/sys/wl_linux.c" <<C
static struct pci_device_id wl_id_table[] =
{
	{ PCI_ANY_ID, PCI_ANY_ID, PCI_ANY_ID, PCI_ANY_ID,
	PCI_CLASS_NETWORK_OTHER << 8, 0xffff00, 0 },
	{ 0 }
};
static int __devinit
wl_pci_probe(struct pci_dev *pdev, const struct pci_device_id *ent)
{
	if (($filter)
		return (-ENODEV);
}
C
    tar --zstd -cf "$work/wl.pkg" -C "$d" usr && WL_SUM=$(sha256sum "$work/wl.pkg" | cut -d' ' -f1)
}
wl_pkg || exit 1

# ---------------------------------------------------------- the archive
# desc DIR NAME VERSION [FIELD VALUE...]: a database entry.
desc() {
    local d=$1 name=$2 ver=$3
    shift 3
    mkdir -p "$d/$name-${ver#*:}"
    {
        printf '%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "$name" "$ver"
        while (($#)); do printf '%%%s%%\n%s\n\n' "$1" "$2"; shift 2; done
    } >"$d/$name-${ver#*:}/desc"
}
# files DIR PKG-VER PATH...: a files-database entry.
files() {
    local d=$1/$2
    shift 2
    mkdir -p "$d"
    printf '%%FILES%%\n%s\n' "$@" >"$d/files"
}
db() { tar -czf "$2" -C "$1" .; }
make_day() {
    rm -rf "$work/db" && mkdir -p "$work/db"/{core,extra,corefiles,extrafiles} "$A/core/os/x86_64" "$A/extra/os/x86_64"
    desc "$work/db/core" linux 9.9.9.test1-1 FILENAME linux-9.9.9.test1-1-x86_64.pkg.tar.zst SHA256SUM "${1:-$SUM}"
    desc "$work/db/core" linux-firmware 20991231-1 DEPENDS "$(printf 'linux-firmware-intel\nlinux-firmware-atheros')"
    desc "$work/db/core" linux-firmware-intel 20991231-1
    # A package whose name starts like the kernel's: never mistaken for it.
    desc "$work/db/core" linux-api-headers 9.9-1
    desc "$work/db/extra" nvidia-open 620.1.2-3
    desc "$work/db/extra" broadcom-wl-dkms "$WL_VER" FILENAME "broadcom-wl-dkms-$WL_VER-x86_64.pkg.tar.zst" SHA256SUM "${2:-$WL_SUM}"
    files "$work/db/corefiles" linux-firmware-intel-20991231-1 usr/lib/firmware/ usr/lib/firmware/i915/test_dmc.bin.zst \
        usr/lib/firmware/iwlwifi-so-a0-gf-a0-c86.ucode.zst usr/lib/firmware/iwlwifi-so-a0-gf-a0-c100.ucode.zst \
        usr/lib/firmware/intel/ibt-0040-0041.sfi.zst
    files "$work/db/corefiles" linux-firmware-atheros-20991231-1 usr/lib/firmware/fake/WCN0000/amss.bin.zst
    files "$work/db/corefiles" linux-firmware-marvell-20991231-1 usr/lib/firmware/mrvl/pcie8897_uapsta.bin.zst
    files "$work/db/corefiles" wireless-regdb-2099-1 usr/lib/firmware/regulatory.db
    files "$work/db/corefiles" linux-firmware-broadcom-20991231-1 usr/lib/firmware/brcm/bcm43xx-0.fw.zst
    files "$work/db/extrafiles" linux-firmware-realtek-x-20991231-1 usr/lib/firmware/rtw89/rtw8922a_fw.bin.xz
    db "$work/db/core" "$A/core/os/x86_64/core.db"
    db "$work/db/corefiles" "$A/core/os/x86_64/core.files"
    db "$work/db/extra" "$A/extra/os/x86_64/extra.db"
    db "$work/db/extrafiles" "$A/extra/os/x86_64/extra.files"
    cp "$work/linux.pkg" "$A/core/os/x86_64/linux-9.9.9.test1-1-x86_64.pkg.tar.zst"
    cp "$work/wl.pkg" "$A/extra/os/x86_64/broadcom-wl-dkms-$WL_VER-x86_64.pkg.tar.zst"
}
make_day
readme() { # readme VERSION COUNT: NVIDIA's README with COUNT GPUs
    {
        printf 'NVIDIA Linux Open GPU Kernel Module Source\n\nThis is the source release of the NVIDIA Linux open GPU kernel modules,\nversion %s.\n\n' "$1"
        printf '| Product Name | PCI ID |\n| --- | --- |\n'
        for ((i = 0; i < $2; i++)); do printf '| NVIDIA Test %d | %04X |\n' "$i" $((0x2b80 + i)); done
        printf '| NVIDIA Test sub | 2B80 10DE 1234 |\n\nAfter the table.\n'
    } >"$work/nv-$1.md"
}
readme 620.1.2 120

rm -rf "$work/p" && mkdir -p "$work/p"
cp -a "$ROOT/packaging/." "$work/p/"
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=$DAY|" "$work/p/snapshot.conf"
rm -f "$work/p/hardware-coverage/linux.tsv"
OUT=$work/p/hardware-coverage/linux.tsv
gen() { HWCOV_ARCHIVE_URL=file://$work/archive HWCOV_NVIDIA_README="file://$work/nv-@VERSION@.md" bash "$work/p/hardware-coverage.sh" "$@"; }

check "a day is read" gen "$OUT"
check "the snapshot and the kernel are named" has "snapshot	$DAY" "$OUT"
check "with the package's SHA-256" has "linux	9.9.9.test1-1	$SUM" "$OUT"
check "linux-firmware's parts are the base set's" bash -c "grep -P '^base-firmware' '$OUT' | cut -f2 | tr '\n' ' ' | grep -qx 'linux-firmware-atheros linux-firmware-intel '"
check "a GPU id with its class" has "pci	i915	8086	7d67	03...." "$OUT"
check "a subsystem's alias is the same id, once" bash -c "[[ \$(grep -c '^pci	i915	8086	7d67' '$OUT') == 1 ]]"
check "a class-only alias is any vendor and device" has "pci	thunderbolt	*	*	0c0340" "$OUT"
check "an alias with no class takes scope.conf's, marked" has "pci	fakewifi	17cb	1107	~0280.." "$OUT"
check "a virtual GPU is read too" has "pci	bochs	1234	1111	~03...." "$OUT"
check "a built-in driver is read from the kernel image" has "pci	builtwifi	10ec	8922	~0280.." "$OUT"
check "its firmware too, from extra.files, .xz" has "fw-package	builtwifi	linux-firmware-realtek-x" "$OUT"
check "outside scope.conf: not read" hasnt "driver	e1000e	kernel/drivers/net/ethernet/intel/e1000e" "$OUT"
check "a module with no PCI id is not a driver" bash -c "! grep -q '^driver	drm_helper' '$OUT'"
check "unless scope.conf names it (btusb)" has "driver	btusb	kernel/drivers/bluetooth" "$OUT"
check "btusb's firmware package" has "fw-package	btusb	linux-firmware-intel" "$OUT"
check "firmware by exact name" has "fw-package	i915	linux-firmware-intel" "$OUT"
check "firmware no package has is said" has "fw-missing	i915	i915/gone.bin" "$OUT"
check "a module's firmware includes what the modules it needs name" has "fw-package	fakewifi	wireless-regdb" "$OUT"
check "a directory pattern" has "fw-package	fakewifi	linux-firmware-atheros" "$OUT"
check "an older firmware API is what the driver loads" bash -c "grep -qx 'fw-package	fakewifi	linux-firmware-intel' '$OUT' && ! grep -q 'fw-missing	fakewifi	iwlwifi' '$OUT'"
check "a part the base set lacks is named" has "fw-package	fakewifi	linux-firmware-marvell" "$OUT"
check "NVIDIA's README ids, the subsystem row once" bash -c "[[ \$(grep -c '^pci	nvidia	10de	' '$OUT') == 120 ]] && grep -qx 'pci	nvidia	10de	2b80	~03....' '$OUT'"
check "an id a driver takes on some boards only: those boards" has "pci	bcma	14e4	4365	~0280..	1028:0016,103c:804a" "$OUT"
check "an id it takes on every board: no boards" has "pci	bcma	14e4	43a0	~0280.." "$OUT"
check "on some boards and on every board: every board" has "pci	bcma	14e4	4331	~0280.." "$OUT"
check "a board's alias with a class" has "pci	thunderbolt	8086	1513	088000	2222:1111" "$OUT"
check "a core driver with no PCI id named in scope.conf" has "driver	brcmsmac	kernel/drivers/net/wireless/broadcom/brcm80211/brcmsmac" "$OUT"
check "its firmware's package" has "fw-package	brcmsmac	linux-firmware-broadcom" "$OUT"
check "b43's firmware is in no package" has "fw-missing	b43	b43/ucode5.fw" "$OUT"
check "broadcom-wl-dkms with the package's SHA-256" has "broadcom-wl-dkms	$WL_VER	$WL_SUM" "$OUT"
check "wl is a driver, read from its binary" has "driver	wl	broadcom-wl-dkms wlc_hybrid.o_shipped wlc_chipmatch" "$OUT"
check "wl's ids are its table's, Broadcom's, sorted" bash -c "[[ \$(grep -P '^pci\twl\t' '$OUT' | cut -f3,4 | tr '\t\n' ': ') == '14e4:4311 14e4:4312 14e4:4313 14e4:4315 14e4:4318 14e4:4319 14e4:431a 14e4:431b 14e4:431c 14e4:431d 14e4:4320 14e4:4321 14e4:4324 14e4:4325 14e4:4328 14e4:4329 14e4:432a 14e4:432b 14e4:432c 14e4:4365 14e4:43a0 14e4:4727 ' ]]"
cp "$OUT" "$work/first.tsv"
gen "$OUT" >"$work/second.log" 2>&1
check "a second run changes nothing" bash -c "grep -q ': unchanged' '$work/second.log' && cmp -s '$OUT' '$work/first.tsv'"
# The kernel's drivers, sorted; then nvidia and wl, which are not the
# kernel's (NVIDIA's README, Broadcom's binary).
check "sorted the same way every time" bash -c "grep -n '^driver' '$OUT' | cut -f2 | head -n -2 | LC_ALL=C sort -c && [[ \$(grep '^driver' '$OUT' | cut -f2 | tail -n 2 | tr '\n' ' ') == 'nvidia wl ' ]]"

make_day 0000000000000000000000000000000000000000000000000000000000000000
refuse "a kernel package that is not the database's: refused" 'does not have the SHA-256' gen "$work/x.tsv"
check "and nothing written" test ! -e "$work/x.tsv"
make_day
readme 620.1.2 5
refuse "NVIDIA's table not found: refused" 'lists 5 GPUs' gen "$work/x.tsv"
readme 620.9.9 120 && cp "$work/nv-620.9.9.md" "$work/nv-620.1.2.md"
refuse "another version's README: refused" 'not the one of 620.1.2' gen "$work/x.tsv"
readme 620.1.2 120
make_day "" 0000000000000000000000000000000000000000000000000000000000000000
refuse "a broadcom-wl-dkms that is not the database's: refused" 'broadcom-wl-dkms.*does not have the SHA-256' gen "$work/x.tsv"
wl_pkg "4311 43a0" twolen && make_day
refuse "a wlc_chipmatch of another shape: refused" "2 'cmp rax, imm32'" gen "$work/x.tsv"
wl_pkg "4311 43a0" filter && make_day
refuse "a wl_pci_probe with another filter: refused" "wl_pci_probe's vendor and device filter" gen "$work/x.tsv"
wl_pkg "4311 1234" && make_day
refuse "an id wl's own probe refuses: refused" 'refuses: 1234' gen "$work/x.tsv"
wl_pkg "4311 4311" && make_day
refuse "an id listed twice: refused" 'lists a device twice' gen "$work/x.tsv"
check "and nothing written" test ! -e "$work/x.tsv"
wl_pkg "4311 43a0" && make_day
refuse "fewer ids than any wl ever had: refused" "gave 2 ids: not wl's table" gen "$work/x.tsv"
wl_pkg && make_day
printf 'module  nosuchmodule  0d11..\n' >>"$work/p/hardware-coverage/scope.conf"
refuse "scope.conf naming a module the kernel lacks: refused" 'nosuchmodule' gen "$work/x.tsv"
cp "$ROOT/packaging/hardware-coverage/scope.conf" "$work/p/hardware-coverage/scope.conf"
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=2026/11/30|" "$work/p/snapshot.conf"
refuse "a day not in the archive: refused" 'cannot download' gen "$work/x.tsv"

# A new kernel with a new Wi-Fi driver: the run says what came.
sed -i "s|^SNAPSHOT=.*|SNAPSHOT=$DAY|" "$work/p/snapshot.conf"
module newwifi drivers/net/wireless/new 'alias=pci:v000014C3d00007935sv*sd*bc*sc*i*'
tar --zstd -cf "$work/linux.pkg" -C "$work/pkg" usr || exit 1
SUM=$(sha256sum "$work/linux.pkg" | cut -d' ' -f1)
make_day
gen "$OUT" >"$work/third.log" 2>&1
check "a new driver is said" grep -q '^    + driver newwifi' "$work/third.log"
check "with its ids" grep -q '^    + pci newwifi	14c3	7935' "$work/third.log"
check "and written" has "pci	newwifi	14c3	7935	~0280.." "$OUT"

# ---------------------------------------------------- the real file's place
# The weekly snapshot move makes the data again and commits it.
W=$ROOT/.github/workflows/move-snapshot.yml
check "move-snapshot.yml runs the script after the move" bash -c "grep -q 'bash packaging/hardware-coverage.sh' '$W'"
check "and commits what it wrote" bash -c "grep -E '^ +git add ' '$W' | grep -q 'packaging/hardware-coverage/linux.tsv'"
check "the committed data is the snapshot's" bash -c "grep -qx \"snapshot	\$(sed -n 's/^SNAPSHOT=//p' '$ROOT/packaging/snapshot.conf')\" '$ROOT/packaging/hardware-coverage/linux.tsv'"

printf 'hardware_coverage_test: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL == 0 ]]
