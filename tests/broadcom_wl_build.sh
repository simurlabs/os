#!/usr/bin/env bash
# Broadcom's wl built by DKMS on real kernel headers (ADR 0071): Arch's
# broadcom-wl-dkms from the snapshot and Simurvan's (packaging/broadcom-wl-dkms,
# Arch's plus 024-linux704.patch), each built as a machine builds it, with
# `dkms build` against /usr/lib/modules/KERNEL/build.
#
#   tests/broadcom_wl_build.sh snapshot OUT ARCH_PKG OUR_PKG
#       On every kernel whose headers are installed here (the snapshot's
#       linux-headers and linux-lts-headers): both packages build wl, and
#       the source the compiler sees (each .c preprocessed) is the same
#       but for line numbers (024 adds lines above code it does not
#       change), so on these kernels Simurvan's package is Arch's.
#   tests/broadcom_wl_build.sh rc OUT ARCH_PKG OUR_PKG TARBALL SHA256
#       Linux 7.4 (a release candidate's tarball, pinned by its sha256),
#       configured as the snapshot's linux is (its .config, olddefconfig)
#       and prepared for external modules: Arch's package must FAIL to
#       build wl there on the removed ndo_do_ioctl (the failure this
#       package exists for: if it builds, the check is out of date), and
#       Simurvan's must build it (what wl.ko needs from that tree is said).
#
# Runs as root on Arch Linux (the CI container), with dkms, base-devel
# and, for rc, bc, cpio, perl, libelf, openssl. Every log lands in OUT.
set -Eeuo pipefail
shopt -s inherit_errexit

MODE=${1:?snapshot or rc}
OUT=${2:?OUT}
ARCH_PKG=$(realpath -- "${3:?ARCH_PKG}")
OUR_PKG=$(realpath -- "${4:?OUR_PKG}")
NAME=broadcom-wl
VER=6.30.223.271
mkdir -p -- "$OUT"
OUT=$(realpath -- "$OUT")
die() { printf '::error::broadcom-wl: %s\n' "$*" >&2; exit 1; }
say() { printf '== %s\n' "$*" | tee -a "$OUT/summary.txt"; }
((EUID == 0)) || die "run as root"

# One package's DKMS source in place (the two conflict: same files).
use_pkg() { # use_pkg FILE
    pacman -Q broadcom-wl-dkms >/dev/null 2>&1 && pacman -Rdd --noconfirm broadcom-wl-dkms >/dev/null
    # The DKMS hook builds for every kernel here as it installs; its result
    # is not this test's (it fails on purpose on 7.4, and a failing hook
    # may set pacman's status): what is installed is checked instead.
    local want log
    want=$(bsdtar -xOf "$1" .PKGINFO | sed -n 's/^pkgver = //p')
    log=$OUT/install-$(basename -- "$1").log
    pacman -U --noconfirm "$1" >"$log" 2>&1 || true
    [[ $(pacman -Q broadcom-wl-dkms 2>/dev/null) == "broadcom-wl-dkms $want" ]] ||
        { cat "$log"; die "cannot install $1"; }
    [[ -f /usr/src/$NAME-$VER/dkms.conf ]] || die "$1 has no /usr/src/$NAME-$VER/dkms.conf"
    dkms add -m "$NAME" -v "$VER" >/dev/null 2>&1 || true
}

# dkms build for one kernel; the log is kept, the status returned.
build() { # build TAG KERNEL
    local tag=$1 k=$2 log=$OUT/dkms-$1-$2.log tree=/var/lib/dkms/$NAME/$VER ko
    if dkms build -m "$NAME" -v "$VER" -k "$k" --force >"$log" 2>&1; then
        # DKMS keeps a built module (compressed as the kernel wants) and
        # its make.log under the kernel's own directory.
        local made
        made=$(find "$tree/$k" -path '*/log/make.log' -print -quit)
        cp -- "${made:-$log}" "$OUT/make-$tag-$k.log"
        ko=$(find "$tree/$k" -path '*/module/wl.ko*' -print -quit)
        [[ -n $ko ]] || { cat "$log"; die "DKMS said built, but kept no wl.ko for $k ($tag)"; }
        case $ko in
        *.zst) zstd -dcq -- "$ko" >"$OUT/wl-$tag-$k.ko" ;;
        *.xz) xz -dc -- "$ko" >"$OUT/wl-$tag-$k.ko" ;;
        *.gz) gzip -dc -- "$ko" >"$OUT/wl-$tag-$k.ko" ;;
        *) cp -- "$ko" "$OUT/wl-$tag-$k.ko" ;;
        esac
        return 0
    fi
    cp -- "$tree/build/make.log" "$OUT/make-$tag-$k.log" 2>/dev/null || cp -- "$log" "$OUT/make-$tag-$k.log"
    return 1
}

# The four C files, preprocessed by kbuild with the module's own flags.
preprocess() { # preprocess TAG KERNEL
    local tag=$1 k=$2 d=/var/tmp/wl-pp f
    rm -rf -- "$d" && cp -a -- "/usr/src/$NAME-$VER" "$d"
    for f in src/shared/linux_osl src/wl/sys/wl_linux src/wl/sys/wl_iw src/wl/sys/wl_cfg80211_hybrid; do
        # wl_linux.c prints __DATE__ and __TIME__: one fixed moment for both.
        SOURCE_DATE_EPOCH=0 KBUILD_NOPEDANTIC=1 make -s -C "/usr/lib/modules/$k/build" M="$d" "$f.i" >>"$OUT/pp-$tag-$k.log" 2>&1 ||
            { cat "$OUT/pp-$tag-$k.log"; die "cannot preprocess $f for $k ($tag)"; }
        mkdir -p -- "$OUT/pp-$tag-$k/$(dirname -- "$f")"
        cp -- "$d/$f.i" "$OUT/pp-$tag-$k/$f.i"
    done
}

kernels() { # every kernel here with a build tree, one per line
    local b
    for b in /usr/lib/modules/*/build; do
        [[ -f $b/Makefile ]] && basename -- "$(dirname -- "$b")"
    done
}

case $MODE in
snapshot)
    mapfile -t ks < <(kernels)
    ((${#ks[@]} >= 2)) || die "want the snapshot's linux and linux-lts headers, found: ${ks[*]:-none}"
    for tag in arch simurvan; do
        pkg=$ARCH_PKG
        [[ $tag == simurvan ]] && pkg=$OUR_PKG
        use_pkg "$pkg"
        for k in "${ks[@]}"; do
            build "$tag" "$k" || { tail -n 40 "$OUT/make-$tag-$k.log" 2>/dev/null; die "$tag's wl does not build on $k"; }
            say "$tag: wl builds on $k ($(sha256sum <"$OUT/wl-$tag-$k.ko" | cut -c1-16))"
            preprocess "$tag" "$k"
        done
    done
    for k in "${ks[@]}"; do
        # 024 adds lines above code it leaves alone, so that code's line
        # numbers move. Line markers and blank lines (which the
        # preprocessor writes by line) are left out; then a line may differ
        # only in its numbers, and only where a line number is: a line that
        # names the source file (__FILE__ beside __LINE__: printk's index,
        # WARN, BUG). Anything else that differs fails.
        python3 - "$OUT/pp-arch-$k" "$OUT/pp-simurvan-$k" >"$OUT/pp-diff-$k.txt" <<'PY' ||
import os, re, sys
a_dir, b_dir = sys.argv[1:3]
num = re.compile(r"[0-9]+")
bad = moved = 0
for root, _, files in os.walk(a_dir):
    for f in sorted(files):
        pa = os.path.join(root, f)
        pb = os.path.join(b_dir, os.path.relpath(pa, a_dir))
        code = lambda p: [l for l in open(p, errors="replace").read().split("\n") if l.strip() and not l.startswith("# ")]
        la, lb = code(pa), code(pb)
        if len(la) != len(lb):
            print(f"{pb}: {len(lb)} lines, Arch's {len(la)}"); bad += 1; continue
        for i, (x, y) in enumerate(zip(la, lb), 1):
            if x == y:
                continue
            if num.sub("N", x) == num.sub("N", y) and '"src/' in x:
                moved += 1; continue
            bad += 1
            print(f"{pb}:{i}: differs beyond line numbers\n< {x[:400]}\n> {y[:400]}")
print(f"lines that differ only in their line number: {moved}; other differences: {bad}")
sys.exit(1 if bad else 0)
PY
            { head -c 6000 "$OUT/pp-diff-$k.txt"; die "on $k the source Simurvan's package compiles differs from Arch's"; }
        say "$k: the preprocessed source of Simurvan's package is Arch's but for line numbers ($(tail -n1 "$OUT/pp-diff-$k.txt"))"
        if cmp -s "$OUT/wl-arch-$k.ko" "$OUT/wl-simurvan-$k.ko"; then
            say "$k: wl.ko is byte for byte the same"
        else
            say "$k: wl.ko differs in bytes only (same source; build metadata)"
        fi
    done
    ;;
rc)
    TARBALL=${5:?TARBALL}
    SHA=${6:?SHA256}
    [[ $SHA =~ ^[0-9a-f]{64}$ ]] || die "not a sha256: $SHA"
    printf '%s  %s\n' "$SHA" "$TARBALL" | sha256sum -c - >/dev/null || die "$TARBALL is not the pinned file"
    mapfile -t ks < <(kernels)
    ((${#ks[@]})) || die "no snapshot kernel headers to take the configuration from"
    cfg=''
    for k in "${ks[@]}"; do
        [[ $k == *-lts ]] && continue
        cfg=/usr/lib/modules/$k/build/.config
    done
    [[ -f $cfg ]] || die "no .config of the snapshot's linux"
    src=/var/tmp/linux-rc
    rm -rf -- "$src" && mkdir -p -- "$src"
    tar -xzf "$TARBALL" -C "$src" --strip-components=1
    cp -- "$cfg" "$src/.config"
    # Only what preparing for external modules needs: no BTF (pahole and a
    # vmlinux), no module signing key.
    "$src/scripts/config" --file "$src/.config" -d DEBUG_INFO_BTF -d MODULE_SIG_ALL -d MODULE_SIG \
        --set-str MODULE_SIG_KEY '' --set-str SYSTEM_TRUSTED_KEYS '' --set-str SYSTEM_REVOCATION_KEYS ''
    make -s -C "$src" olddefconfig >"$OUT/rc-config.log" 2>&1 || { cat "$OUT/rc-config.log"; die "olddefconfig failed"; }
    grep -qx 'CONFIG_CFG80211=[ym]' "$src/.config" || die "the 7.4 configuration has no cfg80211"
    make -s -C "$src" -j"$(nproc)" modules_prepare >"$OUT/rc-prepare.log" 2>&1 ||
        { tail -n 40 "$OUT/rc-prepare.log"; die "modules_prepare failed"; }
    k=$(make -s -C "$src" kernelrelease)
    [[ $k == 7.4.* ]] || die "the tarball is not Linux 7.4: $k"
    mkdir -p -- "/usr/lib/modules/$k"
    ln -sfn -- "$src" "/usr/lib/modules/$k/build"
    say "Linux $k prepared with the snapshot's configuration ($cfg)"
    # No vmlinux here, so no Module.symvers: modpost names each symbol wl.ko
    # needs as undefined, as a warning; each is checked below.
    export KBUILD_MODPOST_WARN=1

    use_pkg "$ARCH_PKG"
    if build arch "$k"; then
        die "Arch's broadcom-wl-dkms builds on $k: the failure 024-linux704.patch fixes is not there (is this check out of date?)"
    fi
    grep -qE "has no member named .ndo_do_ioctl." "$OUT/make-arch-$k.log" ||
        { tail -n 40 "$OUT/make-arch-$k.log"; die "Arch's package fails on $k, but not on ndo_do_ioctl"; }
    say "before: Arch's broadcom-wl-dkms does not build on $k ($(grep -c 'error:' "$OUT/make-arch-$k.log") errors, the first:)"
    grep -m1 'error:' "$OUT/make-arch-$k.log" | tee -a "$OUT/summary.txt"

    use_pkg "$OUR_PKG"
    build simurvan "$k" || { tail -n 40 "$OUT/make-simurvan-$k.log" 2>/dev/null; die "Simurvan's wl does not build on $k"; }
    say "after: Simurvan's broadcom-wl-dkms builds wl on $k ($(sha256sum <"$OUT/wl-simurvan-$k.ko" | cut -c1-16))"
    ! grep -E '(error|warning):' "$OUT/make-simurvan-$k.log" | grep -vE 'modpost: .* undefined!|is missing|Module.symvers' >"$OUT/rc-warnings.txt" ||
        say "compiler warnings on $k (not failures): $(wc -l <"$OUT/rc-warnings.txt"), in rc-warnings.txt"

    # What wl.ko needs from the kernel, against what the 7.4 source exports
    # by name (EXPORT_SYMBOL*): said, not judged. Exports made by other
    # macros (static calls, tracepoints, the x86 thunks) are not read, so
    # a name in rc-unread.txt is only a name to look at; whether wl loads
    # is for a machine with the card to say.
    export LC_ALL=C
    # The module's own undefined symbols (modpost reports only the first
    # few without a Module.symvers).
    nm -u --format=just-symbols "$OUT/wl-simurvan-$k.ko" | sort -u >"$OUT/rc-needed.txt"
    [[ -s $OUT/rc-needed.txt ]] || die "wl.ko on $k names no symbol it needs: rc-needed.txt cannot be read"
    grep -rhoP --include='*.[chS]' 'EXPORT_SYMBOL(_GPL)?(_NS(_GPL)?)?\(\s*\K[A-Za-z0-9_]+' "$src" | sort -u >"$OUT/rc-exported.txt"
    comm -23 "$OUT/rc-needed.txt" "$OUT/rc-exported.txt" >"$OUT/rc-unread.txt" || true
    say "wl.ko needs $(wc -l <"$OUT/rc-needed.txt") kernel symbols on $k; $(wc -l <"$OUT/rc-unread.txt") not found as EXPORT_SYMBOL* by name (rc-unread.txt): $(tr '\n' ' ' <"$OUT/rc-unread.txt")"
    ;;
*) die "snapshot or rc, not $MODE" ;;
esac
say "PASS ($MODE)"
