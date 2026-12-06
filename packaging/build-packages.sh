#!/usr/bin/env bash
# Build the simurvan packages into OUT_DIR with makepkg. Runs on Arch Linux
# (or an Arch container) as root: makepkg itself runs as the unprivileged
# user `builder`, created if missing.
#
#   packaging/build-packages.sh OUT_DIR [--bin PREBUILT_SIMURVAN] [--quickshell]
#                                       [--hyprland] [--plymouth] [--greetd]
#                                       [--nvidia-580xx] [--only PACKAGE]...
#
# --only builds just the named packages (simurvan, simurvan-keyring,
# simurvan-snapshot, quickshell, hyprland, plymouth, greetd, and
# nvidia-580xx for both packages of --nvidia-580xx): installer/install.sh
# needs only the keyring to trust the repository, with no Rust build.
#
# --quickshell also builds Simurvan's Quickshell (ADR 0015) against the Qt
# installed here, and --hyprland Simurvan's patched Hyprland (ADR 0038)
# against the libraries installed here: run them on a system that follows
# the Arch snapshot (packaging/use-snapshot.sh), or they link whatever this
# machine has. --plymouth and --greetd build Simurvan's Plymouth and greetd
# (ADR 0049: the boot screen's frame handed on) the same way.
#
# --nvidia-580xx builds NVIDIA's 580 legacy driver (ADR 0042 H2b):
# nvidia-580xx-utils, and nvidia-580xx, the kernel modules for the
# linux-headers installed here, which must be the snapshot's linux that
# packaging/nvidia-580xx/PKGBUILD names (its build refuses any other).
# Both read the same NVIDIA .run, downloaded once (SRCDEST). They are not
# free software: they are published to [simurvan-nonfree] only (ADR 0043,
# the Packages workflow's nonfree job), never with the packages above.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
OUT=${1:?OUT_DIR}
shift
BIN=''
QUICKSHELL=0
HYPRLAND=0
PLYMOUTH=0
GREETD=0
NVIDIA580=0
ONLY=()
while (($#)); do
    case $1 in
        --bin) BIN=$(realpath -- "$2"); shift ;;
        --quickshell) QUICKSHELL=1 ;;
        --hyprland) HYPRLAND=1 ;;
        --plymouth) PLYMOUTH=1 ;;
        --greetd) GREETD=1 ;;
        --nvidia-580xx) NVIDIA580=1 ;;
        --only)
            [[ ${2:-} =~ ^(simurvan|simurvan-keyring|simurvan-snapshot|quickshell|hyprland|plymouth|greetd|nvidia-580xx)$ ]] ||
                { echo "--only: not a package here: ${2:-}" >&2; exit 2; }
            ONLY+=("$2")
            shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
die() { printf 'build-packages: %s\n' "$*" >&2; exit 1; }

((EUID == 0)) || die "run as root (makepkg runs as the user builder)"
command -v makepkg >/dev/null || die "makepkg not found (pacman/base-devel)"
id builder >/dev/null 2>&1 || useradd -m builder
mkdir -p -- "$OUT"
OUT=$(realpath -- "$OUT")

# makepkg writes next to the PKGBUILD and reads the checkout through git:
# work on a copy owned by builder. Never under /tmp: arch-chroot
# (build-aarch64.sh) mounts a tmpfs there, sized at half the runner's
# memory, and simurvan's release and test builds outgrew it on 2026-12-06
# ("No space left on device" in check(), Packages (aarch64) 47596671295,
# with 87 GB free on the runner's disk). /var/tmp is on that disk.
work=$(mktemp -d -p /var/tmp simurvan-build.XXXXXX)
cp -a -- "$ROOT/." "$work/src"
# One download of each source for every package that names it.
mkdir -p -- "$work/sources"
chown -R builder: "$work"
git config --system --add safe.directory '*' 2>/dev/null || true
env_bin=()
if [[ -n $BIN ]]; then
    install -m755 -o builder -- "$BIN" "$work/simurvan"
    env_bin+=(SIMURVAN_BIN="$work/simurvan")
fi
pkgs=(simurvan simurvan-keyring simurvan-snapshot)
if ((${#ONLY[@]})); then
    pkgs=()
    for p in "${ONLY[@]}"; do
        case $p in
            quickshell) QUICKSHELL=1 ;;
            hyprland) HYPRLAND=1 ;;
            plymouth) PLYMOUTH=1 ;;
            greetd) GREETD=1 ;;
            nvidia-580xx) NVIDIA580=1 ;;
            *) pkgs+=("$p") ;;
        esac
    done
fi
# The packages built from someone else's source against the snapshot's
# libraries: makepkg runs with --nodeps as builder, so install what each
# needs first (sonames are provided by the packages also named).
own_build() { # own_build NAME
    local deps
    # shellcheck disable=SC2016
    mapfile -t deps < <(bash -c 'source "$1"; printf "%s\n" "${depends[@]}" "${makedepends[@]}"' _ "$ROOT/packaging/$1/PKGBUILD" | grep -v '\.so$' | sed 's/[<>=].*//')
    pacman -S --needed --noconfirm "${deps[@]}" >/dev/null || die "cannot install $1's build dependencies"
    pkgs+=("$1")
}
if ((QUICKSHELL)); then own_build quickshell; fi
if ((HYPRLAND)); then own_build hyprland; fi
if ((PLYMOUTH)); then own_build plymouth; fi
if ((GREETD)); then own_build greetd; fi
# The user space first: the modules' package depends on it.
if ((NVIDIA580)); then own_build nvidia-580xx-utils && own_build nvidia-580xx; fi
# shellcheck disable=SC2016  # $1 is expanded by the inner bash
for pkg in "${pkgs[@]}"; do
    runuser -u builder -- env "${env_bin[@]}" PKGDEST="$work/out" SRCDEST="$work/sources" \
        bash -c 'cd "$1/src/packaging/$2" && makepkg --noconfirm --nodeps --cleanbuild' _ "$work" "$pkg"
done
cp -- "$work"/out/*.pkg.tar.* "$OUT/"
rm -rf -- "$work"
ls -1 "$OUT"
