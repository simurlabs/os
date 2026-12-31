#!/usr/bin/env bash
# Build the simurvan packages into OUT_DIR with makepkg. Runs on Arch Linux
# (or an Arch container) as root: makepkg itself runs as an unprivileged
# system account this build makes for itself and removes again
# (installer/install.sh runs this on the person's own machine).
#
#   packaging/build-packages.sh OUT_DIR [--bin PREBUILT_SIMURVAN] [--quickshell]
#                                       [--hyprland] [--plymouth] [--greetd]
#                                       [--simurvan-nvim] [--yaru-icon-theme]
#                                       [--yay] [--heroic-games-launcher]
#                                       [--simurvan-themes]
#                                       [--nvidia-580xx] [--broadcom-wl-dkms]
#                                       [--only PACKAGE]...
#
# --only builds just the named packages (simurvan, simurvan-keyring,
# simurvan-snapshot, quickshell, hyprland, plymouth, greetd, simurvan-nvim,
# yaru-icon-theme, yay, heroic-games-launcher, simurvan-themes, nvidia-580xx for both packages of --nvidia-580xx,
# broadcom-wl-dkms, linux-t2, linux-surface): installer/install.sh needs only the keyring to trust the
# repository, with no Rust build.
#
# linux-t2 and linux-surface, Simurvan's hardware kernels (ADR 0068
# decision 4), are built only with --only, each alone: a kernel build
# takes an hour or more (the Packages workflow's hardware-kernels jobs).
# makepkg checks the kernel tarball's and Arch's patch's PGP signatures
# against the recipe's validpgpkeys in the build account's own keyring, so the keys
# of packaging/hardware-kernels/keys are imported there first, and only
# those.
#
# --quickshell also builds Simurvan's Quickshell (ADR 0015) against the Qt
# installed here, and --hyprland Simurvan's patched Hyprland (ADR 0038)
# against the libraries installed here: run them on a system that follows
# the Arch snapshot (packaging/use-snapshot.sh), or they link whatever this
# machine has. --plymouth and --greetd build Simurvan's Plymouth and greetd
# (ADR 0049: the boot screen's frame handed on) the same way.
#
# --simurvan-nvim builds Simurvan's Neovim (ADR 0235): its pinned plugins
# and the tree-sitter parsers it compiles. Its compiled parsers are not
# known to come out the same bytes twice, so the Packages workflow builds
# it only when its version is not published, like the four above.
#
# --yaru-icon-theme builds the Yaru icon theme, the desktop's default icon
# theme (ADR 0236), from its pinned release tarball. makepkg stamps its
# files with the build's time, so a rebuild is not the same bytes either:
# built only when its version is not published, like the five above.
#
# --yay builds yay, the AUR helper for the terminal (ADR 0362), from its
# pinned release tarball; its Go modules are fetched by its prepare() and
# checked against go.sum. A rebuild is not the same bytes (makepkg's
# build time): built only when its version is not published, like the
# six above.
#
# --heroic-games-launcher repackages Heroic's pinned upstream release
# (ADR 0365) for the Install page's Games section; makepkg's build time
# makes a rebuild other bytes, so it is built only when its version is not
# published, like the seven above.
#
# --simurvan-themes builds the themes the desktop ships with (ADR 0401)
# from the simurlabs/simurvan-themes commit its PKGBUILD pins; makepkg's
# build time makes a rebuild other bytes, so it is built only when its
# version is not published, like the eight above.
#
# --nvidia-580xx builds NVIDIA's 580 legacy driver (ADR 0042 H2b):
# nvidia-580xx-utils, and nvidia-580xx, the kernel modules for the
# linux-headers installed here, which must be the snapshot's linux that
# packaging/nvidia-580xx/PKGBUILD names (its build refuses any other).
# Both read the same NVIDIA .run, downloaded once (SRCDEST). They are not
# free software: they are published to [simurvan-nonfree] only (ADR 0043,
# the Packages workflow's nonfree job), never with the packages above.
#
# --broadcom-wl-dkms builds Arch's broadcom-wl-dkms with the patch for
# Linux 7.4 (ADR 0071): DKMS source, built on no kernel here. Not free
# software either, and published nowhere yet: the Broadcom wl workflow
# builds it to test it.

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
NVIM=0
YARU=0
YAY=0
HEROIC=0
THEMES=0
NVIDIA580=0
BROADCOMWL=0
ONLY=()
KERNELS=()
while (($#)); do
    case $1 in
        --bin) BIN=$(realpath -- "$2"); shift ;;
        --quickshell) QUICKSHELL=1 ;;
        --hyprland) HYPRLAND=1 ;;
        --plymouth) PLYMOUTH=1 ;;
        --greetd) GREETD=1 ;;
        --simurvan-nvim) NVIM=1 ;;
        --yaru-icon-theme) YARU=1 ;;
        --yay) YAY=1 ;;
        --heroic-games-launcher) HEROIC=1 ;;
        --simurvan-themes) THEMES=1 ;;
        --nvidia-580xx) NVIDIA580=1 ;;
        --broadcom-wl-dkms) BROADCOMWL=1 ;;
        --only)
            [[ ${2:-} =~ ^(simurvan|simurvan-keyring|simurvan-snapshot|quickshell|hyprland|plymouth|greetd|simurvan-nvim|yaru-icon-theme|yay|heroic-games-launcher|simurvan-themes|nvidia-580xx|broadcom-wl-dkms|linux-t2|linux-surface)$ ]] ||
                { echo "--only: not a package here: ${2:-}" >&2; exit 2; }
            ONLY+=("$2")
            shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
die() { printf 'build-packages: %s\n' "$*" >&2; exit 1; }

((EUID == 0)) || die "run as root (makepkg runs as an account the build makes)"
command -v makepkg >/dev/null || die "makepkg not found (pacman/base-devel)"
# What this build adds to the machine goes again when it ends, however
# it ends: its work copy and its account (audit SH-M5).
work='' builder='' export_dir=''
cleanup() {
    if [[ -n $builder ]]; then
        # Anything still running as it is this build's own leftover (a
        # gpg-agent from a source signature check).
        pkill -KILL -u "$builder" 2>/dev/null || true
        userdel "$builder" >/dev/null 2>&1 ||
            printf 'build-packages: could not remove the account %s this build made\n' "$builder" >&2
    fi
    if [[ -n $export_dir ]]; then rm -rf -- "$export_dir"; fi
    [[ -n $work ]] && rm -rf -- "$work"
}
trap cleanup EXIT
mkdir -p -- "$OUT"
OUT=$(realpath -- "$OUT")

# makepkg writes next to the PKGBUILD and reads the checkout through git:
# work on a copy owned by the build account. Never under /tmp: arch-chroot
# (build-aarch64.sh) mounts a tmpfs there, sized at half the runner's
# memory, and simurvan's release and test builds outgrew it on 2026-12-06
# ("No space left on device" in check(), Packages (aarch64) 47596671295,
# with 87 GB free on the runner's disk). /var/tmp is on that disk.
work=$(mktemp -d -p /var/tmp simurvan-build.XXXXXX)
# makepkg runs as a system account made for this build alone: no login, no
# home but the work copy, a name of its own. Never an account the machine
# had (a build box's `builder`): its processes may be running and could
# write into the work copy while the packages are built that install.sh
# then installs as root (audit SH-22). A name already taken is refused.
useradd --system --no-create-home --home-dir "$work" --shell /usr/bin/nologin "simurvan-build-$$" ||
    die "cannot make the build account simurvan-build-$$ (an account by that name is not this build's)"
builder=simurvan-build-$$
# git refuses a checkout another user owns (CVE-2022-24765), as root's
# here when install.sh runs this on the person's own clone. The exception
# is given to these git commands and to makepkg alone, in their own
# environment (git's "command" scope, which git trusts for
# safe.directory), never in /etc/gitconfig, where it turned the check off
# for every user of the machine, root included (audit SH-M5).
safe_git=(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*')
src_git() { env "${safe_git[@]}" git -C "$ROOT" "$@"; }
# The copy is the checkout's files as git sees them: tracked ones as they
# are now, and new ones not ignored. Never .git, target/ or out/: a whole
# history, a cargo build and the last ISO, gigabytes copied into /var/tmp
# on the person's own machine for nothing (audit SH-12). Not a checkout
# (a source tarball): the tree as it is.
mkdir -p -- "$work/src"
if [[ $(src_git rev-parse --show-toplevel 2>/dev/null) -ef $ROOT ]]; then
    src_git ls-files -z --cached --others --exclude-standard |
        while IFS= read -r -d '' f; do [[ -e $ROOT/$f || -L $ROOT/$f ]] && printf '%s\0' "$f"; done |
        tar -C "$ROOT" --null --no-recursion -T - -cf - | tar -C "$work/src" -xf - ||
        die "cannot copy the checkout"
else
    cp -a -- "$ROOT/." "$work/src"
fi
# One download of each source for every package that names it.
mkdir -p -- "$work/sources"
chown -R "$builder": "$work"
env_bin=("${safe_git[@]}")
# make runs one job at a time unless told otherwise, and Arch's
# makepkg.conf leaves its MAKEFLAGS="-j2" commented out: every make under
# makepkg (the hardware kernels' `make all`, greetd's man pages) used one
# core. linux-t2's build on a 4-core runner was cancelled still compiling
# at Hardware kernels' 345-minute limit (PR #211, ADR 0068). makepkg gets
# a job per core unless the caller set MAKEFLAGS (kept as it is); a
# makepkg.conf that sets MAKEFLAGS still wins, as makepkg reads it last.
# Kbuild and the other makefiles build the same files in any order.
env_bin+=(MAKEFLAGS="${MAKEFLAGS:--j$(nproc)}")
if [[ -n $BIN ]]; then
    install -m755 -o "$builder" -- "$BIN" "$work/simurvan"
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
            simurvan-nvim) NVIM=1 ;;
            yaru-icon-theme) YARU=1 ;;
            yay) YAY=1 ;;
            heroic-games-launcher) HEROIC=1 ;;
            simurvan-themes) THEMES=1 ;;
            nvidia-580xx) NVIDIA580=1 ;;
            broadcom-wl-dkms) BROADCOMWL=1 ;;
            linux-t2 | linux-surface) KERNELS+=("$p") ;;
            *) pkgs+=("$p") ;;
        esac
    done
fi
# simurvan's version counts the checkout's commits, which the copy has
# not (no .git): read here, and refused here without the whole history
# (the PKGBUILD's _revision, audit SH-17).
for p in "${pkgs[@]}"; do
    [[ $p == simurvan ]] || continue
    # shellcheck disable=SC2016  # $1 and $2 are expanded by the inner bash
    rev=$(env "${safe_git[@]}" bash -c 'source "$1" && _revision "$2"' _ "$ROOT/packaging/simurvan/PKGBUILD" "$ROOT") ||
        die "simurvan's version needs this checkout's whole git history"
    env_bin+=(SIMURVAN_REVISION="$rev")
done
# The packages built from someone else's source against the snapshot's
# libraries: makepkg runs with --nodeps as the build account, so install what each
# needs first (sonames are provided by the packages also named).
# Downloaded first, through pacman-fetch, as use-snapshot.sh does (ADR
# 0019): the machine follows the snapshot, whose mirrorlist tries the live
# mirrors (CacheServer) before the archive, and a live mirror that still
# has a snapshot package but no longer its .sig fails a plain `pacman -S`
# outright; pacman never asks the archive for the signature. That is how
# linux-t2's and linux-surface's builds failed on 2026-12-12 (llvm and
# clang-libs 23.1.5-1, 404 for the .sig on fastly.mirror.pkgbuild.com).
# Fetch and install read one configuration, so the install finds in the
# cache exactly what was downloaded; PACMAN_CONF names another one (the
# tests' stand-in mirror), /etc/pacman.conf otherwise. pacman-fetch's
# output stays in the log: it says which pass got the files, so a cache
# that keeps failing shows (ADR 0019 decision 3).
PACMAN_CONF=${PACMAN_CONF:-/etc/pacman.conf}
own_build() { # own_build NAME
    local deps
    # shellcheck disable=SC2016
    mapfile -t deps < <(bash -c 'source "$1"; printf "%s\n" "${depends[@]}" "${makedepends[@]}"' _ "$ROOT/packaging/$1/PKGBUILD" | grep -v '\.so$' | sed 's/[<>=].*//')
    bash "$ROOT/packaging/pacman-fetch.sh" --config "$PACMAN_CONF" --needed "${deps[@]}" ||
        die "cannot download $1's build dependencies, from the package caches or the archive (nothing installed)"
    pacman --config "$PACMAN_CONF" -S --needed --noconfirm "${deps[@]}" >/dev/null ||
        die "cannot install $1's build dependencies"
    pkgs+=("$1")
}
# simurvan's own build needs one tool beyond cargo and git: qsb
# (qt6-shadertools) builds the moving wallpapers' shaders in its package()
# (ADR 0355), and makepkg runs with --nodeps, so it is installed here.
if [[ " ${pkgs[*]} " == *" simurvan "* ]]; then
    bash "$ROOT/packaging/pacman-fetch.sh" --config "$PACMAN_CONF" --needed qt6-shadertools ||
        die "cannot download qt6-shadertools (simurvan's shaders), from the package caches or the archive"
    pacman --config "$PACMAN_CONF" -S --needed --noconfirm qt6-shadertools >/dev/null ||
        die "cannot install qt6-shadertools (simurvan's shaders)"
fi
if ((QUICKSHELL)); then own_build quickshell; fi
if ((HYPRLAND)); then own_build hyprland; fi
if ((PLYMOUTH)); then own_build plymouth; fi
if ((GREETD)); then own_build greetd; fi
if ((NVIM)); then own_build simurvan-nvim; fi
if ((YARU)); then own_build yaru-icon-theme; fi
if ((YAY)); then own_build yay; fi
if ((HEROIC)); then own_build heroic-games-launcher; fi
if ((THEMES)); then own_build simurvan-themes; fi
# The user space first: the modules' package depends on it.
if ((NVIDIA580)); then own_build nvidia-580xx-utils && own_build nvidia-580xx; fi
if ((BROADCOMWL)); then own_build broadcom-wl-dkms; fi
# The hardware kernels' signers, in a keyring of the build account's own under the
# work copy (GNUPGHOME: runuser keeps root's HOME, and nothing of root's or
# the machine's keyring is trusted), checked to be exactly the recipe's
# validpgpkeys; makepkg reads the same keyring.
for k in "${KERNELS[@]}"; do
    keys=("$work"/src/packaging/hardware-kernels/keys/*.asc)
    # shellcheck disable=SC2016
    want=$(bash -c 'source "$1" >/dev/null; printf "%s\n" "${validpgpkeys[@]}"' _ "$ROOT/packaging/$k/PKGBUILD" | sort)
    # Each file is the key its name says (its primary key's fingerprint).
    have=$(for f in "${keys[@]}"; do
        gpg --batch --show-keys --with-colons -- "$f" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }'
    done | sort)
    [[ $want == "$have" && $have == "$(for f in "${keys[@]}"; do basename -- "$f" .asc; done | sort)" ]] ||
        die "packaging/hardware-kernels/keys is not $k's validpgpkeys"
    if [[ ! -d $work/gnupg ]]; then
        install -d -m700 -o "$builder" -- "$work/gnupg"
        env_bin+=(GNUPGHOME="$work/gnupg")
    fi
    runuser -u "$builder" -- env GNUPGHOME="$work/gnupg" gpg --batch --quiet --import -- "${keys[@]}" ||
        die "cannot import the hardware kernels' signing keys for the build account"
    own_build "$k"
done
# shellcheck disable=SC2016  # $1 is expanded by the inner bash
for pkg in "${pkgs[@]}"; do
    runuser -u "$builder" -- env "${env_bin[@]}" PKGDEST="$work/out" SRCDEST="$work/sources" \
        bash -c 'cd "$1/src/packaging/$2" && makepkg --noconfirm --nodeps --cleanbuild' _ "$work" "$pkg"
done
# makepkg owns these paths. Enumerate and read them as the builder, and
# publish only new regular files from a private staging directory.
export_dir=$(mktemp -d -- "$OUT/.export.XXXXXX")
# The caller's checkout and working directory can be private (install.sh).
(cd / && runuser -u "$builder" -- find -P "$work/out" -mindepth 1 -maxdepth 1 -name '*.pkg.tar*' -printf '%f\0') >"$export_dir/names"
declare -A expected=() archives=()
for pkg in "${pkgs[@]}"; do
    expected[$pkg]=1
    case $pkg in linux-t2 | linux-surface) expected[$pkg-headers]=1 ;; esac
done
artifacts=()
while IFS= read -r -d '' file; do
    [[ ${file%.sig} =~ ^([a-z0-9@._+-]+)-[a-zA-Z0-9:+._~]+-[0-9]+(\.[0-9]+)*-(any|x86_64|aarch64)\.pkg\.tar(\.[a-z0-9]+)?$ ]] ||
        die "invalid package artifact name: $file"
    pkg=${BASH_REMATCH[1]}
    [[ ${expected[$pkg]:-} ]] || die "unexpected package artifact: $file"
    if [[ $file != *.sig ]]; then
        [[ ! ${archives[$pkg]:-} ]] || die "multiple archives for $pkg"
        archives[$pkg]=$file
    fi
    # Perl is supplied by base-devel via automake. Open directories without
    # following links, then check and read the same open file descriptor.
    # O_NONBLOCK keeps opening a FIFO from hanging before the type check.
    # shellcheck disable=SC2016
    runuser -u "$builder" -- /usr/bin/perl -MFcntl=:DEFAULT -e '
        for my $path ($ARGV[0], "out") {
            sysopen(my $dir, $path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) or die "$path: $!\n";
            chdir($dir) or die "$path: $!\n";
        }
        my $name = $ARGV[1];
        sysopen(my $in, $name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or die "$name: $!\n";
        -f $in or die "$name: not a regular file\n";
        while (1) {
            defined(read($in, my $buf, 1024 * 1024)) or die "$name: $!\n";
            last unless length $buf;
            print $buf or die "write $name: $!\n";
        }
        close(STDOUT) or die "write $name: $!\n";
    ' -- "$work" "$file" >"$export_dir/$file" || die "cannot export $file"
    artifacts+=("$file")
done <"$export_dir/names"
for pkg in "${!expected[@]}"; do
    [[ ${archives[$pkg]:-} ]] || die "no archive built for $pkg"
done
for file in "${artifacts[@]}"; do
    [[ $file != *.sig || -f $export_dir/${file%.sig} ]] || die "missing package for $file"
done
for file in "${artifacts[@]}"; do
    mv -fT -- "$export_dir/$file" "$OUT/$file"
done
rm -- "$export_dir/names"
rmdir -- "$export_dir"
export_dir=''
ls -1 "$OUT"
