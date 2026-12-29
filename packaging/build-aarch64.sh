#!/usr/bin/env bash
# Build the simurvan packages for aarch64 against the pinned copy (ADR 0018,
# decision 1): an Arch root made only from the copy's files, our build
# inside it, the copy as its only repositories.
#
#   KEY_FPR=... packaging/build-aarch64.sh WORK OUT_DIR [--quickshell]
#
# WORK is the work directory of `aarch64-snapshot.sh all`, signed with
# KEY_FPR (a throwaway key is enough: it only has to be trusted inside this
# root). Needs root, an aarch64 host, pacstrap and arch-chroot
# (arch-install-scripts). The checkout must have its whole history:
# simurvan's version counts commits.
# OUT_DIR must be new, with existing root-owned parents and no symlinks.
# Shared writable parents such as /tmp must have the sticky bit set.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/.." && pwd)
readonly HERE ROOT
die() { printf 'build-aarch64: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }
# What is left on the disk this builds on, said at the points a build ran
# out of it (and when it fails, below), so a full disk is read, not guessed.
disk() { say "disk $1: $(df -h --output=avail,pcent "$W" | tail -n 1 | tr -s ' ') free/used"; }

make_output_dir() {
    local rest=$OUT parent=/ part info owner mode
    if [[ $rest != /* ]]; then
        cd -P -- .
        rest=$PWD/$rest
    fi
    while [[ $rest == */ ]]; do rest=${rest%/}; done
    rest=${rest#/}
    while :; do
        # Check from / downward. One non-dereferencing stat verifies the
        # next entry is a root-owned directory. A checked parent prevents
        # other users replacing it, including under a root-owned sticky dir.
        info=$(stat -c '%u %f' -- "$parent") || die "cannot inspect output parent: $parent"
        read -r owner mode <<< "$info"
        if [[ $owner != 0 ]] ||
            (( (16#$mode & 0170000) != 0040000 ||
               ((16#$mode & 0022) != 0 && (16#$mode & 01000) == 0) )); then
            die "unsafe output parent: $parent"
        fi
        [[ $rest == */* ]] || break
        part=${rest%%/*}
        rest=${rest#*/}
        case $part in
            '' | .) ;;
            ..) die "OUT_DIR must not contain '..'" ;;
            *) parent=${parent%/}/$part ;;
        esac
    done
    case $rest in
        '' | . | ..) die "OUT_DIR must name a new directory" ;;
    esac
    OUT=${parent%/}/$rest
    mkdir -m 0755 -- "$OUT" || die "cannot create fresh output directory: $OUT"
}

W=${1:?WORK}
OUT=${2:?OUT_DIR}
shift 2
extra=()
while (($#)); do
    case $1 in
        --quickshell) extra+=(--quickshell) ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done
((EUID == 0)) || die "run as root"
[[ $(uname -m) == aarch64 ]] || die "run on an aarch64 host, not $(uname -m)"
[[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
for t in pacstrap arch-chroot; do command -v "$t" >/dev/null || die "$t (arch-install-scripts) is missing"; done
W=$(cd -- "$W" && pwd)
[[ -f $W/locked ]] || die "$W is not a copy made from the lock (aarch64-snapshot.sh all)"
[[ $(git -C "$ROOT" rev-parse --is-shallow-repository) == false ]] ||
    die "the checkout is shallow: simurvan's version counts commits (packaging/fetch-history.sh after the checkout)"

# What our PKGBUILDs need to build and run, less the packages they make.
# Version constraints are dropped: the copy has one version of each.
# Names may be provisions (cargo is rust's); pacman resolves them.
build_deps() {
    local b
    for b in "$HERE"/*/PKGBUILD; do
        (
            arch=() depends=() depends_aarch64=() makedepends=() makedepends_aarch64=() pkgname=()
            # shellcheck disable=SC1090
            source "$b" >/dev/null 2>&1 || exit 1
            # Built for x86_64 only (hyprland, ADR 0038): Arch Linux ARM's
            # package serves aarch64, nothing here builds it.
            [[ " ${arch[*]} " == *" aarch64 "* || " ${arch[*]} " == *" any "* ]] || exit 0
            printf 'D %s\n' "${depends[@]}" "${depends_aarch64[@]}" "${makedepends[@]}" "${makedepends_aarch64[@]}"
            printf 'O %s\n' "${pkgname[@]}"
        ) || die "cannot read $b"
    done | awk '
        { sub(/[<>=].*/, "", $2) }
        $1 == "O" { own[$2] = 1; next }
        # A soname (libEGL.so) comes with the package that provides it,
        # which the same PKGBUILD lists; pacman would pick a provider itself.
        $2 != "" && $2 !~ /\.so$/ { want[$2] = 1 }
        END { for (p in want) if (!(p in own)) print p }' | LC_ALL=C sort
}

r=$W/buildroot
rm -rf -- "$r"
mapfile -t deps < <(build_deps)
((${#deps[@]})) || die "no build dependencies found"
say "build root: base-devel git and ${#deps[@]} dependencies, from the copy only"
bash "$HERE/aarch64-rootfs.sh" "$W" "$r" base-devel git "${deps[@]}"
disk "after the build root"

# Inside the root, pacman knows the copy and nothing else, trusting only
# the key it was signed with.
install -d -- "$r/copy" "$r/src" "$r/out"
mount --bind -o ro -- "$W/repo" "$r/copy"
trap 'status=$?; umount -- "$r/copy" 2>/dev/null || true; ((status == 0)) || disk "at the failure"' EXIT
cat >"$r/etc/pacman.conf" <<'CONF'
# Written by packaging/build-aarch64.sh: the pinned aarch64 copy only.
[options]
Architecture = aarch64
SigLevel = Required
LocalFileSigLevel = Required

[simurvan-core]
Server = file:///copy/core

[simurvan-extra]
Server = file:///copy/extra
CONF
arch-chroot "$r" pacman-key --init >/dev/null 2>&1
install -m644 -- "$W/client/key.asc" "$r/copy-key.asc"
arch-chroot "$r" pacman-key --add /copy-key.asc >/dev/null 2>&1
arch-chroot "$r" pacman-key --lsign-key "$KEY_FPR" >/dev/null 2>&1
arch-chroot "$r" pacman -Sy --noconfirm >/dev/null

# The checkout, with its history, owned by root inside (build-packages.sh
# copies it for the user builder).
cp -a -- "$ROOT/." "$r/src/"
disk "before the build"
arch-chroot "$r" bash /src/packaging/build-packages.sh /out "${extra[@]}"

make_output_dir
n=0
for p in "$r"/out/*.pkg.tar.zst; do
    [[ -f $p ]] || die "the build made no packages"
    case $p in
        *-aarch64.pkg.tar.zst | *-any.pkg.tar.zst) ;;
        *) die "$(basename -- "$p") is neither aarch64 nor any" ;;
    esac
    install -m 0644 -T -- "$p" "$OUT/${p##*/}"
    n=$((n + 1))
done
for want in simurvan simurvan-keyring simurvan-snapshot; do
    matches=("$OUT/$want-"[0-9]*.pkg.tar.zst)
    [[ -f ${matches[0]:-} ]] || die "$want was not built"
done
say "built $n packages for aarch64 against the copy"
