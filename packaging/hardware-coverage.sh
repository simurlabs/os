#!/usr/bin/env bash
# The hardware coverage data (ADR 0044): what the snapshot's kernel can
# drive, read from the kernel itself, so a test can hold the hardware table
# (system/usr/share/simurvan/config/hardware.toml) to it.
#
#   packaging/hardware-coverage.sh [OUT]   (default: packaging/hardware-coverage/linux.tsv)
#
# From the Arch Linux Archive on SNAPSHOT's day (snapshot.conf), and nothing
# else of Arch's:
#
# - the `linux` package of that day's core, checked against the SHA-256 the
#   day's core.db gives for it, its modules indexed by depmod (Arch's
#   package carries no modules.alias: pacman's hook makes it), then
#   * every PCI id of every module under the directories of
#     hardware-coverage/scope.conf (display, NPU, Wi-Fi, Bluetooth,
#     cameras, sensor hubs, Thunderbolt/USB4), with its class when the
#     alias gives one;
#   * every firmware file those modules and the modules they depend on name
#     (modinfo's firmware: lines), and the package of that day's core or
#     extra that carries it (core.files, extra.files: linux-firmware is split
#     in Arch, and its meta package does not pull every part);
# - linux-firmware's own dependencies: the parts the base set installs;
# - the PCI ids NVIDIA's open kernel modules support, from the README of the
#   exact nvidia-open version of that day's extra (NVIDIA's own list: the
#   modules' aliases match every NVIDIA display device);
# - the PCI ids Broadcom's wl takes (ADR 0068), from the broadcom-wl-dkms
#   package of that day's extra, checked against the SHA-256 extra.db gives:
#   its alias is every network controller of class 0x0280, so the ids are
#   read from the table of wlc_chipmatch in the binary object the module is
#   linked from (broadcom-wl-ids.py, which says why and refuses any other
#   shape).
#
# The output is sorted and the same for the same day: running it again
# changes nothing. The weekly snapshot move runs it (move-snapshot.yml), so a
# new kernel's new hardware reaches the coverage test
# (crates/simurvan-install-core/src/hardware_coverage.rs) in the same pull
# request. Needs curl, tar, zstd, kmod (depmod, modinfo), python3, sha256sum;
# no root. HWCOV_ARCHIVE_URL and HWCOV_NVIDIA_README (a URL with @VERSION@)
# are for tests (tests/hardware_coverage_test.sh).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-$HERE/hardware-coverage/linux.tsv}
SCOPE=$HERE/hardware-coverage/scope.conf
die() { printf 'hardware-coverage: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

for t in curl tar zstd depmod modinfo python3 sha256sum; do
    command -v "$t" >/dev/null || die "needs $t"
done

# shellcheck source=snapshot.conf
source "$HERE/snapshot.conf"
ARCHIVE=${HWCOV_ARCHIVE_URL:-$ARCHIVE_URL}
README_URL=${HWCOV_NVIDIA_README:-https://raw.githubusercontent.com/NVIDIA/open-gpu-kernel-modules/@VERSION@/README.md}
base=$ARCHIVE/$SNAPSHOT

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
get() { curl -fsSL --retry 3 -o "$2" "$1" || die "cannot download $1"; }

say "snapshot $SNAPSHOT: databases"
for r in core extra; do
    get "$base/$r/os/x86_64/$r.db" "$work/$r.db"
    get "$base/$r/os/x86_64/$r.files" "$work/$r.files"
    mkdir -p "$work/$r"
    tar -xzf "$work/$r.db" -C "$work/$r"
done
# pkgdir NAME REPO: the desc directory of package NAME in REPO's database
# (its directory is NAME-VERSION-REL; the desc's %NAME% decides).
pkgdir() {
    local d
    for d in "$work/$2/$1"-*/; do
        [[ -f $d/desc && $(sed -n '/^%NAME%$/{n;p;q}' "$d/desc") == "$1" ]] && { printf '%s' "${d%/}"; return 0; }
    done
    return 1
}
field() { sed -n "/^%$2%\$/,/^\$/{/^%$2%\$/d;/^\$/d;p}" "$1/desc"; }

lx=$(pkgdir linux core) || die "no linux in $SNAPSHOT's core.db"
lx_ver=$(field "$lx" VERSION)
lx_file=$(field "$lx" FILENAME)
lx_sum=$(field "$lx" SHA256SUM)
[[ -n $lx_ver && -n $lx_file && $lx_sum =~ ^[0-9a-f]{64}$ ]] || die "linux's entry in core.db is incomplete"
fw=$(pkgdir linux-firmware core) || die "no linux-firmware in $SNAPSHOT's core.db"
fw_ver=$(field "$fw" VERSION)
nv=$(pkgdir nvidia-open extra) || die "no nvidia-open in $SNAPSHOT's extra.db"
nv_ver=$(field "$nv" VERSION)
nv_up=${nv_ver#*:}
nv_up=${nv_up%-*}
wl=$(pkgdir broadcom-wl-dkms extra) || die "no broadcom-wl-dkms in $SNAPSHOT's extra.db"
wl_ver=$(field "$wl" VERSION)
wl_file=$(field "$wl" FILENAME)
wl_sum=$(field "$wl" SHA256SUM)
[[ -n $wl_ver && -n $wl_file && $wl_sum =~ ^[0-9a-f]{64}$ ]] || die "broadcom-wl-dkms's entry in extra.db is incomplete"

say "linux $lx_ver ($lx_file)"
get "$base/core/os/x86_64/$lx_file" "$work/linux.pkg"
[[ $(sha256sum "$work/linux.pkg" | cut -d' ' -f1) == "$lx_sum" ]] ||
    die "$lx_file does not have the SHA-256 core.db gives for it"
mkdir -p "$work/root"
tar --zstd -xf "$work/linux.pkg" -C "$work/root" usr/lib/modules
kver=$(cd "$work/root/usr/lib/modules" && ls)
[[ $kver =~ ^[^[:space:]]+$ && -d $work/root/usr/lib/modules/$kver/kernel ]] ||
    die "the linux package has not exactly one module tree"
depmod -b "$work/root/usr" "$kver"
mods=$work/root/usr/lib/modules/$kver

say "nvidia-open $nv_ver: NVIDIA's list of supported GPUs"
get "${README_URL//@VERSION@/$nv_up}" "$work/nvidia-readme.md"
grep -q "^version $nv_up\.\?$" "$work/nvidia-readme.md" ||
    die "NVIDIA's README is not the one of $nv_up"

say "broadcom-wl-dkms $wl_ver: the devices wl takes"
get "$base/extra/os/x86_64/$wl_file" "$work/wl.pkg"
[[ $(sha256sum "$work/wl.pkg" | cut -d' ' -f1) == "$wl_sum" ]] ||
    die "$wl_file does not have the SHA-256 extra.db gives for it"
mkdir -p "$work/wl"
tar --zstd -xf "$work/wl.pkg" -C "$work/wl" --wildcards \
    'usr/lib/broadcom-wl-dkms/wlc_hybrid.o_shipped' 'usr/src/broadcom-wl-*/src/wl/sys/wl_linux.c' ||
    die "$wl_file has not the files wl is built from"
wl_c=("$work"/wl/usr/src/broadcom-wl-*/src/wl/sys/wl_linux.c)
if ((${#wl_c[@]} != 1)) || [[ ! -f ${wl_c[0]} ]]; then
    die "$wl_file has not exactly one wl source tree"
fi
python3 "$HERE/broadcom-wl-ids.py" "${wl_c[0]}" "$work/wl/usr/lib/broadcom-wl-dkms/wlc_hybrid.o_shipped" >"$work/wl-ids" ||
    die "the devices wl takes cannot be read from $wl_file"

# Every module's firmware lines, by module name (dashes as underscores,
# as modules.alias names them): "module<TAB>firmware".
say "firmware lines of every module"
while IFS= read -r -d '' ko; do
    name=${ko##*/}
    name=${name%%.ko*}
    name=${name//-/_}
    modinfo -F firmware "$ko" | sed "s|^|$name\t|"
done < <(find "$mods/kernel" -name '*.ko*' -print0) >"$work/firmware.tsv"
# Built-in modules name firmware too (modules.builtin.modinfo: NUL-separated
# module.key=value); their aliases are read by hardware-coverage.py.
if [[ -f $mods/modules.builtin.modinfo ]]; then
    tr '\0' '\n' <"$mods/modules.builtin.modinfo" |
        sed -n 's|^\([^.]*\)\.firmware=\(.*\)$|\1\t\2|p' |
        awk 'BEGIN { FS = OFS = "\t" } { gsub(/-/, "_", $1); print }' >>"$work/firmware.tsv"
fi

python3 "$HERE/hardware-coverage.py" \
    --snapshot "$SNAPSHOT" --linux "$lx_ver" --linux-sha256 "$lx_sum" \
    --firmware-version "$fw_ver" --nvidia-open "$nv_ver" \
    --base-firmware <(field "$fw" DEPENDS) \
    --scope "$SCOPE" --modules "$mods" --firmware "$work/firmware.tsv" \
    --files "$work/core.files" --files "$work/extra.files" \
    --nvidia-readme "$work/nvidia-readme.md" \
    --wl-version "$wl_ver" --wl-sha256 "$wl_sum" --wl-ids "$work/wl-ids" >"$work/out.tsv"
mkdir -p "$(dirname -- "$OUT")"
count() { grep -c "^$1"$'\t' "$2" || true; }
if [[ -f $OUT ]] && cmp -s "$work/out.tsv" "$OUT"; then
    say "$OUT: unchanged (linux $lx_ver, linux-firmware $fw_ver)"
else
    # What changed, for the pull request: drivers and ids come and go.
    if [[ -f $OUT ]]; then
        for k in driver pci fw-package; do
            { diff <(grep "^$k"$'\t' "$OUT" | cut -f2- | sort) <(grep "^$k"$'\t' "$work/out.tsv" | cut -f2- | sort) || true; } |
                sed -n "s/^< /    - $k /p; s/^> /    + $k /p" | awk 'NR <= 40'
        done
    fi
    mv -- "$work/out.tsv" "$OUT"
    say "$OUT: written (linux $lx_ver, linux-firmware $fw_ver)"
fi
say "$(count driver "$OUT") drivers, $(count pci "$OUT") PCI ids, $(count fw-missing "$OUT") firmware names no package carries"
