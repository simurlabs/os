#!/usr/bin/env bash
# Simurvan's build of NVIDIA's 580 legacy driver (ADR 0042 H2b), short of
# building it (makepkg needs Arch and the snapshot's linux-headers:
# packaging/build-packages.sh --nvidia-580xx):
#
# - both recipes read the same NVIDIA .run, over https from
#   download.nvidia.com, pinned by one sha256, at the version the hardware
#   table names;
# - nvidia-580xx is pinned to one exact linux (_linux) and depends on it
#   exactly; its build refuses other linux-headers; its package puts each
#   module, zstd-compressed, in that kernel's extramodules, with NVIDIA's
#   license (pacman and the .ko files are stand-ins here);
# - nvidia-580xx-utils carries NVIDIA's license, blacklists nouveau, keeps
#   video memory over suspend and enables NVIDIA's sleep services, and does
#   not offer itself as opengl-driver or vulkan-driver ([simurvan-nonfree] is read
#   before Arch's repositories).
#
# With NVIDIA_RUN=/path/to/NVIDIA-Linux-x86_64-<ver>.run (the real file,
# 397 MB), also: its sha256 is the pinned one, and nvidia-580xx-utils'
# package() runs on its contents (every file it names is there, and no
# link it makes dangles). Without it that part is not run, and says so.
#
# Needs bash, coreutils, zstd; with NVIDIA_RUN also sh, python3, readelf.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
MOD=$ROOT/packaging/nvidia-580xx
UTL=$ROOT/packaging/nvidia-580xx-utils
TABLE=$ROOT/system/usr/share/simurvan/config/hardware.toml
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 20 <<<"$out")"
    fi
}
fails() { ! "$@"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# A PKGBUILD's variables, read the way makepkg reads them.
# shellcheck disable=SC2016
var() { bash -c 'source "$1/PKGBUILD" >/dev/null; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$1" "$2"; }

for f in "$MOD/PKGBUILD" "$UTL/PKGBUILD" "$UTL/nvidia-580xx-utils.install"; do
    check "${f#"$ROOT"/} parses" bash -n "$f"
done

ver=$(var "$MOD" pkgver)
check "one driver version in both recipes" test "$ver" = "$(var "$UTL" pkgver)"
check "the version the hardware table names" grep -qF "Linux-x86_64/$ver/README" "$TABLE"
for p in "$MOD" "$UTL"; do
    n=${p##*/}
    mapfile -t src < <(var "$p" source)
    mapfile -t sums < <(var "$p" sha256sums)
    check "$n: one source, NVIDIA's .run over https" test "${#src[@]}" = 1 -a \
        "${src[0]:-}" = "https://download.nvidia.com/XFree86/Linux-x86_64/$ver/NVIDIA-Linux-x86_64-$ver.run"
    # shellcheck disable=SC2016
    check "$n: pinned by a sha256" bash -c '[[ $1 =~ ^[0-9a-f]{64}$ && $2 == 1 ]]' _ "${sums[0]:-}" "${#sums[@]}"
    check "$n: NVIDIA's license" test "$(var "$p" license)" = LicenseRef-NVIDIA
    check "$n: x86_64 only" test "$(var "$p" arch)" = x86_64
    # shellcheck disable=SC2016  # the recipe's own text
    check "$n: installs NVIDIA's LICENSE" grep -qF '/usr/share/licenses/$pkgname/LICENSE"' "$p/PKGBUILD"
    check "$n: no lib32 dependency (none built here)" fails grep -q 'lib32' <(var "$p" depends)
done
check "the same .run in both" test "$(var "$MOD" sha256sums)" = "$(var "$UTL" sha256sums)"

# ---------------------------------------------------------- nvidia-580xx
linux=$(var "$MOD" _linux)
# shellcheck disable=SC2016
check "_linux is an Arch linux version" bash -c '[[ $1 =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?\.arch[0-9]+-[0-9]+$ ]]' _ "$linux"
check "no DKMS" fails grep -qi 'dkms build\|depends=.*dkms' "$MOD/PKGBUILD"

# Stand-ins: `pacman -Q linux-headers` answers HEADERS, `pacman -Qlq
# linux-headers` lists /usr/lib/modules/KVER/build/; the .ko files are
# empty; modinfo answers for KVER and the driver's version.
fake() { # fake DIR HEADERS KVER
    local d=$1
    mkdir -p "$d/bin" "$d/src/NVIDIA-Linux-x86_64-$ver/kernel" "$d/pkg"
    cat >"$d/bin/pacman" <<EOF
#!/bin/sh
case "\$*" in
"-Q linux-headers") echo "linux-headers $2" ;;
"-Qlq linux-headers") printf '/usr/lib/modules/\\n/usr/lib/modules/$3/\\n/usr/lib/modules/$3/build/\\n/usr/lib/modules/$3/build/version\\n' ;;
*) exit 1 ;;
esac
EOF
    cat >"$d/bin/modinfo" <<EOF
#!/bin/sh
case "\$2" in
vermagic) echo "$3 SMP preempt mod_unload " ;;
version) echo "$ver" ;;
esac
EOF
    chmod +x "$d/bin/pacman" "$d/bin/modinfo"
    for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm nvidia-peermem; do
        printf 'module %s\n' "$m" >"$d/src/NVIDIA-Linux-x86_64-$ver/kernel/$m.ko"
    done
    echo "NVIDIA Driver License Agreement" >"$d/src/NVIDIA-Linux-x86_64-$ver/LICENSE"
}
# run DIR FUNCTION: one function of the recipe, as makepkg would call it.
run() {
    PATH="$1/bin:$PATH" srcdir=$1/src pkgdir=$1/pkg bash -c '
        set -Eeuo pipefail
        source "$1"
        cd "$srcdir"
        "$2"
        printf "%s\n" ${depends[@]+"${depends[@]}"} >"$pkgdir/.depends"' _ "$MOD/PKGBUILD" "$2"
}
kver=${linux/.arch/-arch}
fake "$work/m" "$linux" "$kver"
check "check(): every module is for the kernel" run "$work/m" check
check "package() runs" run "$work/m" package
for m in nvidia nvidia-modeset nvidia-drm nvidia-uvm nvidia-peermem; do
    check "$m.ko.zst in $kver's extramodules" bash -c "zstd -dqc '$work/m/pkg/usr/lib/modules/$kver/extramodules/$m.ko.zst' | grep -qx 'module $m'"
done
check "no uncompressed module left" fails bash -c "find '$work/m/pkg' -name '*.ko' | grep -q ."
check "NVIDIA's license is in the package" test -s "$work/m/pkg/usr/share/licenses/nvidia-580xx/LICENSE"
check "depends on exactly linux=$linux" grep -qx "linux=$linux" "$work/m/pkg/.depends"
check "and on its own user space" grep -qx "nvidia-580xx-utils=$ver" "$work/m/pkg/.depends"
check "nothing outside /usr/lib/modules and the license" fails bash -c "cd '$work/m/pkg' && find . -type f ! -name .depends | grep -v '^./usr/lib/modules/$kver/extramodules/\|^./usr/share/licenses/nvidia-580xx/LICENSE$'"
fake "$work/o" "7.3.5.arch1-1" "7.3.5-arch1-1"
check "build() refuses linux-headers of another linux" fails run "$work/o" build
out=$(run "$work/o" build 2>&1)
check "and says what to do" grep -q 'move the snapshot with packaging/move-snapshot.sh' <<<"$out"
fake "$work/w" "$linux" "$kver"
# shellcheck disable=SC2016  # the stand-in's own $2
printf '#!/bin/sh\n[ "$2" = vermagic ] && echo "7.3.5-arch1-1 SMP preempt mod_unload "\n[ "$2" = version ] && echo "%s"\n' "$ver" >"$work/w/bin/modinfo"
check "check() refuses a module built for another kernel" fails run "$work/w" check
# A first release of a series: 7.4.arch1-1 is the kernel 7.4.0-arch1-1.
fake "$work/z" "7.4.arch1-1" "7.4.0-arch1-1"
check "the kernel release is read from linux-headers' files" bash -c \
    "PATH='$work/z/bin':\$PATH bash -c 'source \"\$1\"; [[ \$(_kernver) == 7.4.0-arch1-1 ]]' _ '$MOD/PKGBUILD'"

# ---------------------------------------------------- nvidia-580xx-utils
check "conflicts with Arch's nvidia-utils" grep -qx nvidia-utils <(var "$UTL" conflicts)
check "not a provider of opengl-driver or vulkan-driver" fails grep -qx 'opengl-driver\|vulkan-driver' <(var "$UTL" provides)
check "blacklists nouveau" grep -qx $'\t\tblacklist nouveau' "$UTL/PKGBUILD"
check "keeps video memory over suspend, in /var/tmp" grep -q 'options nvidia NVreg_PreserveVideoMemoryAllocations=1 NVreg_TemporaryFilePath=/var/tmp' "$UTL/PKGBUILD"
check "its install script enables NVIDIA's sleep services" bash -c "grep -q \"nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service\" '$UTL/nvidia-580xx-utils.install' && grep -q 'post_install' '$UTL/nvidia-580xx-utils.install'"
check "and its recipe names that script" test "$(var "$UTL" install)" = nvidia-580xx-utils.install

if [[ -n ${NVIDIA_RUN:-} ]]; then
    check "NVIDIA_RUN is the pinned .run" test "$(sha256sum <"$NVIDIA_RUN" | cut -d' ' -f1)" = "$(var "$UTL" sha256sums)"
    u=$work/u
    mkdir -p "$u/src" "$u/pkg"
    ln -s "$(realpath -- "$NVIDIA_RUN")" "$u/src/NVIDIA-Linux-x86_64-$ver.run"
    # prepare() runs `bsdtar -xf` on one .tar.bz2: a stand-in that needs
    # neither libarchive nor bzip2 (Python reads it).
    mkdir -p "$u/bin"
    # shellcheck disable=SC2016  # the stand-in's own $1 and $2
    printf '#!/bin/sh\n[ "$1" = -xf ] || exit 2\nexec python3 -c "import sys, tarfile; tarfile.open(sys.argv[1]).extractall()" "$2"\n' >"$u/bin/bsdtar"
    chmod +x "$u/bin/bsdtar"
    # shellcheck disable=SC2016
    check "nvidia-580xx-utils: prepare() and package() on the real .run" env PATH="$u/bin:$PATH" srcdir="$u/src" pkgdir="$u/pkg" bash -c '
        set -Eeuo pipefail
        # Some sandboxes have no /dev/stdin; makepkg on Arch does.
        if [[ ! -e /dev/stdin ]]; then
            install() { local a=() x t; for x in "$@"; do if [[ $x == /dev/stdin ]]; then t=$(mktemp); cat >"$t"; a+=("$t"); else a+=("$x"); fi; done; command install "${a[@]}"; }
        fi
        source "$1/PKGBUILD"
        cd "$srcdir" && prepare
        cd "$srcdir" && package' _ "$UTL"
    check "no dangling link" fails bash -c "find '$u/pkg' -xtype l | grep ."
    check "the GBM backend" test -e "$u/pkg/usr/lib/gbm/nvidia-drm_gbm.so"
    check "the Vulkan ICD" test -s "$u/pkg/usr/share/vulkan/icd.d/nvidia_icd.json"
    check "the EGL vendor file" test -s "$u/pkg/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
    check "libEGL_nvidia.so.0 by its soname" test -e "$u/pkg/usr/lib/libEGL_nvidia.so.0"
    check "nvidia-modprobe is setuid" test -u "$u/pkg/usr/bin/nvidia-modprobe"
    check "the license" cmp -s "$u/src/NVIDIA-Linux-x86_64-$ver/LICENSE" "$u/pkg/usr/share/licenses/nvidia-580xx-utils/LICENSE"
else
    echo "note: NVIDIA_RUN not set: nvidia-580xx-utils' package() on the real .run was not run"
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
