#!/usr/bin/env bash
# Build the Simurvan installer ISO. Runs on Arch Linux (or an Arch
# container/chroot) as root.
#
#   sudo iso/build.sh                  build out/simurvan-<date>-x86_64.iso,
#                                      <date> the commit's (SOURCE_DATE_EPOCH)
#   sudo iso/build.sh --bin PATH       use a prebuilt x86_64 `simurvan` binary
#   sudo iso/build.sh --out DIR        put the ISO in DIR (default: ./out)
#
# The medium checks itself (ADR 0025, ADR 0146): the ISO carries
# simurvan/medium.sha256, the SHA-256 of every other file on it, signed by
# the key in SIMURVAN_MEDIUM_KEY (a secret key file, armored or not; for a
# release the release key, RELEASE_PRIMARY_FPR, which packaging/release-iso.sh
# then requires). Without it the build makes a throwaway key that only this
# ISO trusts (development and CI). The live system's check says whether the
# medium is intact and whether the key that signed it is the release key,
# whose fingerprint the installer has compiled in; it cannot say the ISO is
# Simurvan's (the key and the installer are on it), which is what checking
# the ISO's .sig before writing it is for (docs/INSTALL.md).
#
# SIMURVAN_ISO_COMPRESSION picks how the live root and the system image are
# compressed (iso/compression.sh, ADR 0037): release (the default) or fast,
# for pull request checks only. A fast build is never signed: with
# SIMURVAN_MEDIUM_KEY, or on a tag, it stops. The ISO says which in
# simurvan/build-profile, covered by the medium's manifest, and
# packaging/release-iso.sh refuses anything but release.
#
# SIMURVAN_QUICKSHELL_CACHE=DIR, SIMURVAN_HYPRLAND_CACHE=DIR,
# SIMURVAN_PLYMOUTH_CACHE=DIR, SIMURVAN_GREETD_CACHE=DIR,
# SIMURVAN_NVIM_CACHE=DIR, SIMURVAN_YARU_CACHE=DIR and SIMURVAN_YAY_CACHE=DIR
# (CI only): a Quickshell (Hyprland, Plymouth, greetd, simurvan-nvim,
# yaru-icon-theme, yay) built here is kept in DIR and
# taken from there next time, for the same PKGBUILD and snapshot only (the
# caller keys DIR on both). Unset, nothing is kept.
#
# Needs: archiso (with squashfs-tools), base-devel (makepkg), git, gnupg,
# libarchive (bsdtar), and either cargo or --bin.
# Uses ~6 GB in a private workspace under /var/tmp. Set SIMURVAN_ISO_WORK
# to a new absolute directory under root-controlled parents to use another
# disk. The build prints the workspace path and leaves it for inspection.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
BIN='' OUT="$ROOT/out"
while (($#)); do
    case $1 in
        --bin | --out) (($# > 1)) || { echo "$1 needs a value; usage: iso/build.sh [--bin PATH] [--out DIR] (--help)" >&2; exit 2; } ;;&
        --bin) BIN=$2; shift ;;
        --out) OUT=$2; shift ;;
        -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Check from / downward so each directory entry is protected before it is
# inspected. A root-owned sticky directory (such as /var/tmp) protects its
# root-owned entries even when other users can create their own entries.
check_work_parent() {
    local dir=$1 parent owner mode
    if [[ $dir != / ]]; then
        parent=${dir%/*}
        check_work_parent "${parent:-/}"
    fi
    [[ -d $dir && ! -L $dir ]] || die "workspace ancestor must be a real directory: $dir"
    read -r owner mode < <(stat -c '%u %a' -- "$dir") || die "cannot inspect workspace ancestor: $dir"
    if [[ $owner != 0 ]] || (((8#$mode & 0022) != 0 && (8#$mode & 01000) == 0)); then
        die "workspace ancestor must be owned by root and protected from unprivileged writes or renames: $dir"
    fi
}

create_workspace() {
    local requested=${SIMURVAN_ISO_WORK:-} parent
    if [[ -z $requested ]]; then
        check_work_parent /var/tmp
        WORK=$(umask 077 && mktemp -d -- /var/tmp/simurvan-iso.XXXXXXXX) ||
            die "cannot create a workspace under /var/tmp"
    else
        [[ $requested == /* && $requested != / && $requested == "$(realpath -ms -- "$requested")" ]] ||
            die "SIMURVAN_ISO_WORK must be a new absolute directory without . or .. components"
        parent=${requested%/*}
        check_work_parent "${parent:-/}"
        # Single mkdir: never accept, remove or reuse an existing entry.
        mkdir -m 700 -- "$requested" || die "cannot create a new workspace at $requested"
        WORK=$requested
    fi
}

# Every timestamp the build writes (mkarchiso's squashfs and ISO 9660 dates, the
# ISO's name, label and version in profiledef.sh, makepkg's builddate) is
# the commit's, never the clock's: two builds of one commit name and date
# their ISO alike (audit SH-16). A SOURCE_DATE_EPOCH the caller set wins,
# as everywhere it is honoured. safe.directory: sudo on a person's checkout.
if [[ -z ${SOURCE_DATE_EPOCH:-} ]]; then
    SOURCE_DATE_EPOCH=$(git -c safe.directory="$ROOT" -C "$ROOT" log -1 --format=%ct 2>/dev/null) ||
        die "no commit to date the build by in $ROOT: build from a git checkout, or set SOURCE_DATE_EPOCH"
    say "timestamps: SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH, the time of commit $(git -c safe.directory="$ROOT" -C "$ROOT" rev-parse --short=12 HEAD)"
else
    say "timestamps: SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH, as set by the caller"
fi
[[ $SOURCE_DATE_EPOCH =~ ^[0-9]+$ ]] || die "SOURCE_DATE_EPOCH is not a number of seconds: $SOURCE_DATE_EPOCH"
export SOURCE_DATE_EPOCH

# shellcheck source=compression.sh disable=SC1091
source "$ROOT/iso/compression.sh"
iso_compression "${SIMURVAN_ISO_COMPRESSION:-release}" || exit 2
if [[ $ISO_COMPRESSION != release ]]; then
    [[ -z ${SIMURVAN_MEDIUM_KEY:-} ]] ||
        die "a $ISO_COMPRESSION build is never signed: SIMURVAN_MEDIUM_KEY is for release builds (ADR 0037)"
    [[ ${GITHUB_REF:-} != refs/tags/* ]] ||
        die "a $ISO_COMPRESSION build on $GITHUB_REF: a tag builds a release (ADR 0037)"
fi
say "compression: $ISO_COMPRESSION (live root $SFS_COMP, system image zstd -$IMAGE_ZSTD_LEVEL)"

((EUID == 0)) || die "run as root (mkarchiso needs it)"
command -v mkarchiso >/dev/null || die "install archiso first: pacman -S archiso"
# The block image (iso/root-image.sh, ADR 0087) is built with the system
# image: mkfs.btrfs with SOURCE_DATE_EPOCH (btrfs-progs 7.3 or later).
if [[ ${SIMURVAN_ISO_IMAGE:-1} != 0 && ${SIMURVAN_ROOT_IMAGE:-1} != 0 ]]; then
    command -v mkfs.btrfs >/dev/null || die "install btrfs-progs first: pacman -S btrfs-progs"
fi
[[ -d /usr/share/archiso/configs/releng ]] || die "archiso releng profile not found"

if [[ -z $BIN ]]; then
    command -v cargo >/dev/null || die "no cargo; install rust or pass --bin"
    say "building simurvan (release)"
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" -p simurvan-cli -p simurvan-installer
    BIN="${CARGO_TARGET_DIR:-$ROOT/target}/release/simurvan"
fi
# Simurvan's installer (ADR 0022), built with simurvan.
INSTALLER=${INSTALLER:-$(dirname -- "$BIN")/simurvan-installer}
if [[ ! -x $INSTALLER ]]; then
    command -v cargo >/dev/null || die "no simurvan-installer next to $BIN and no cargo to build it"
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" -p simurvan-installer
    INSTALLER="${CARGO_TARGET_DIR:-$ROOT/target}/release/simurvan-installer"
fi
[[ -x $INSTALLER ]] || die "simurvan-installer binary not found at $INSTALLER"
[[ -x $BIN ]] || die "simurvan binary not found at $BIN"
file -b "$BIN" | grep -q 'x86-64' || die "$BIN is not an x86-64 binary"

create_workspace
readonly WORK
say "preparing profile in $WORK"
P="$WORK/profile"
cp -r /usr/share/archiso/configs/releng "$P"
cp -rT "$ROOT/iso/profile/airootfs" "$P/airootfs"
# releng's helper opens Arch's installation guide; Simurvan's ISO names no
# other system (ADR 0070). profiledef.sh lists it no more.
rm -f -- "$P/airootfs/usr/local/bin/Installation_guide"
# systemd 261/262 pulls in systemd-loop@ for a hybrid ISO booted as a CD
# (sector size 2048 against the GPT's 512) and the unit fails, since
# systemd-dissect --attach wants a root partition the ISO does not have:
# a red FAILED on every DVD or VM-CD boot (systemd issue #43605, fixed by
# --relax in v263). archiso mounts the medium itself and never uses that
# loop device, so the live system does without it. Drop this once the
# snapshot has systemd 263. USB sticks (512-byte sectors) never hit it.
mkdir -p "$P/airootfs/etc/systemd/system"
ln -sf /dev/null "$P/airootfs/etc/systemd/system/systemd-loop@.service"
cp "$ROOT/iso/profile/profiledef.sh" "$P/profiledef.sh"
# The live root's compression (iso/compression.sh): profiledef.sh holds the
# release options; a fast build replaces that one line.
iso_profile_sfs "$P/profiledef.sh" ||
    die "the profile's squashfs options are not the $ISO_COMPRESSION ones: $(grep '^airootfs_image_tool_options=' "$P/profiledef.sh")"
# Simurvan's own boot entries (ADR 0026): releng's menus (Arch's names,
# memtest, a 15 s wait) are dropped for iso/profile/efiboot and syslinux,
# which start the default at once with Simurvan's boot screen.
rm -rf -- "$P/efiboot" "$P/syslinux" "$P/grub"
cp -r "$ROOT/iso/profile/efiboot" "$ROOT/iso/profile/syslinux" "$P/"
mapfile -t boot_cfgs < <(grep -rl --include='*.conf' --include='*.cfg' 'archisobasedir=' "$P/efiboot" "$P/syslinux")
((${#boot_cfgs[@]} == 3)) || die "expected 3 boot entries (UEFI x2, BIOS), found ${#boot_cfgs[@]}"
# The speech entry binds its framebuffer console when the DRM driver loads,
# not later (fbcon=nodefer). Arch's kernel defers fbcon's take-over until
# something is drawn; on the live ISO that came ~9 s later, as the root
# login on tty1 started, and udev's 90-vconsole.rules reran
# systemd-vconsole-setup right then: loadkeys met tty1 mid-hangup and
# failed with EIO, a red FAILED on every boot of a VM or a plain GPU.
# The main entries leave the take-over deferred (ADR 0070): while the
# Simurgh shows, the console is bound to no framebuffer, so when the GPU
# driver replaces the firmware's framebuffer nothing mode-sets the
# driver's new, empty one (with fbcon bound early, fbcon did, and the
# screen was black until Plymouth drew on the driver's card: ISO E2E boot
# frames, artifact 16222437395, at 11 s). The console is bound when the
# installer takes the screen (boot-screen handover), after getty, which on
# the live ISO no longer hangs tty1 up (autologin.conf).
if grep -h 'archisobasedir=' "${boot_cfgs[@]}" | grep 'accessibility=on' | grep -qvE '(^|[[:space:]])fbcon=nodefer[[:space:]]'; then
    die "a speech entry is missing fbcon=nodefer"
fi
if grep -h 'archisobasedir=' "${boot_cfgs[@]}" | grep -E '(^|[[:space:]])splash([[:space:]]|$)' | grep -qE '(^|[[:space:]])fbcon=nodefer([[:space:]]|$)'; then
    die "a main entry binds fbcon early (fbcon=nodefer): the GPU driver's arrival would show a black frame under the Simurgh"
fi
# Only the Simurgh shows from the loader to the installer (ADR 0070): no
# status lines unless something fails, no cursor, and the console's black
# is the boot screen's night, as on the installed system (steps.rs QUIET).
# The speech entry keeps its text and cursor for the screen reader.
quiet_set='quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36'
[[ $(grep -hF " $quiet_set " "${boot_cfgs[@]}" | grep -c .) -eq 2 ]] ||
    die "the main UEFI and BIOS entries must start quiet with the splash: $quiet_set"
if grep -rniE 'arch ?linux|install medium|memtest' "$P/efiboot" "$P/syslinux"; then
    die "a boot entry still names Arch (ADR 0026)"
fi
# The boot screen on the live system: the installed system's theme, the
# plymouth package, and its hook in the live initramfs right after udev.
# Its source is Simurvan's boot/plymouth (ADR 0028); Plymouth reads a
# real copy in its own place.
install -d "$P/airootfs/usr/share/plymouth/themes/simurvan"
cp -- "$ROOT"/system/usr/share/simurvan/boot/plymouth/* "$P/airootfs/usr/share/plymouth/themes/simurvan/"
grep -qx 'plymouth' "$P/packages.x86_64" || printf 'plymouth\n' >>"$P/packages.x86_64"
# The console's framebuffer is painted the night before Plymouth lets go
# (ADR 0040 decision 6), as on the installed system: from the Simurgh to the
# installer the screen goes to the night, never a black frame.
install -Dm755 -- "$ROOT/system/usr/share/simurvan/bin/console-night" "$P/airootfs/usr/share/simurvan/bin/console-night"
install -Dm644 -- "$ROOT/system/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-night.conf" \
    "$P/airootfs/etc/systemd/system/plymouth-quit.service.d/simurvan-night.conf"
# The console font sized for the screen (packaging/console-font): the
# installer's glyphs (check, cross, spinner) on every console of the live
# system, as on the installed one.
install -d "$P/airootfs/usr/share/kbd/consolefonts" "$P/airootfs/usr/share/simurvan/bin" \
    "$P/airootfs/etc/systemd/system/multi-user.target.wants"
cp -- "$ROOT"/system/usr/share/simurvan/fonts/simurvan-*.psf.gz "$P/airootfs/usr/share/kbd/consolefonts/"
install -m755 -- "$ROOT/system/usr/share/simurvan/bin/console-font" "$P/airootfs/usr/share/simurvan/bin/console-font"
install -m644 -- "$ROOT/system/usr/lib/systemd/system/simurvan-console-font.service" \
    "$P/airootfs/etc/systemd/system/simurvan-console-font.service"
ln -sf ../simurvan-console-font.service \
    "$P/airootfs/etc/systemd/system/multi-user.target.wants/simurvan-console-font.service"
# The hardware report (ADR 0025 decision 3): device names (hwdata) and
# each disk's own health verdict (smartmontools).
# Limine (ADR 0021, amendment of 2026-12-01): the ISO's UEFI loader comes
# from the live system's own limine package, the pinned version.
# python: boot-screen's console-text gives tty1 back to the text console
# and the console's framebuffer to the screen before Plymouth quits (ADR
# 0070, amendments "no black frame at the handover"); releng pulls it in
# already (archinstall), this says so.
for pkg in hwdata smartmontools limine python; do
    grep -qx "$pkg" "$P/packages.x86_64" || printf '%s\n' "$pkg" >>"$P/packages.x86_64"
done
# The live initramfs's hooks (iso/profile/airootfs/etc/mkinitcpio.conf.d/
# archiso.conf, ADR 0035), in this order: Plymouth right after udev, so the
# boot screen comes up as soon as there is a framebuffer; simurvan-shell
# after it, so a rescue shell quits Plymouth first and gets the keyboard
# (hooks/simurvan-shell); simurvan-medium right after archiso, whose mount
# handler it takes over to find the medium however the ISO reached the
# machine: a written image, a file copy, or the .iso as a file on a Ventoy
# or other multiboot stick (hooks/simurvan-medium). No network boot and no
# filesystems hook: what they add is not needed to reach the live root;
# simurvan-storage instead of block, which adds network storage adapters
# and, with them, Ethernet drivers and their firmware.
hooks_conf=$P/airootfs/etc/mkinitcpio.conf.d/archiso.conf
live_hooks='HOOKS=(base udev plymouth simurvan-shell microcode modconf memdisk archiso simurvan-medium archiso_loop_mnt simurvan-storage keyboard)'
[[ $(grep '^HOOKS=' "$hooks_conf") == "$live_hooks" ]] ||
    die "the live initramfs's hooks in $hooks_conf are not Simurvan's: $(grep '^HOOKS=' "$hooks_conf" | paste -sd' ')"
# Its one GPU driver, bochs (QEMU's standard VGA), loaded before Plymouth
# starts (ADR 0070, amendment of 2026-12-09): loaded from the live root, it
# took the screen from simpledrm under the Simurgh, which froze, and its
# first mode set cleared the screen to black.
[[ $(grep '^MODULES=' "$hooks_conf") == 'MODULES=(bochs)' ]] ||
    die "the live initramfs does not load bochs before Plymouth (MODULES=(bochs) in $hooks_conf)"
install -Dm755 "$INSTALLER" "$P/airootfs/usr/local/bin/simurvan-installer"
# The medium check runs from boot (simurvan-medium-check.service).
mkdir -p "$P/airootfs/etc/systemd/system/multi-user.target.wants"
ln -sf ../simurvan-medium-check.service \
    "$P/airootfs/etc/systemd/system/multi-user.target.wants/simurvan-medium-check.service"
# The Simurgh shows until the installer's first frame (ADR 0070): the
# installer quits Plymouth itself (usr/local/lib/simurvan/boot-screen);
# this unit hands the screen to the console if nothing does.
ln -sf ../simurvan-boot-screen.service \
    "$P/airootfs/etc/systemd/system/multi-user.target.wants/simurvan-boot-screen.service"

# The key the medium's manifest is signed with; the live system checks the
# signature against its public half alone, inside the root image the
# manifest covers, and calls it the release key only when it is
# RELEASE_PRIMARY_FPR (ADR 0146).
MGPG=$WORK/medium-gnupg
# The secret key (for a release, the release signing subkey) never outlives the
# build, however it ends: a die, any failing command under set -e, a
# signal. Before, only the success path below removed it, and a failed
# build left it in the work directory with a gpg-agent holding it (audit
# SH-M4). Safe to run twice; the success path calls it as soon as the
# manifest is signed.
forget_medium_key() {
    gpgconf --homedir "$MGPG" --kill all 2>/dev/null || true
    rm -rf -- "$MGPG"
}
trap forget_medium_key EXIT
install -d -m700 "$MGPG"
if [[ -n ${SIMURVAN_MEDIUM_KEY:-} ]]; then
    gpg --homedir "$MGPG" --batch --quiet --import "$SIMURVAN_MEDIUM_KEY" ||
        die "cannot import SIMURVAN_MEDIUM_KEY"
    say "signing the medium with the key in SIMURVAN_MEDIUM_KEY"
else
    gpg --homedir "$MGPG" --batch --quiet --passphrase '' \
        --quick-generate-key 'Simurvan medium (throwaway, this ISO only)' ed25519 sign never ||
        die "cannot make a throwaway key for the medium"
    say "signing the medium with a throwaway key (no SIMURVAN_MEDIUM_KEY)"
fi
mapfile -t mfprs < <(gpg --homedir "$MGPG" --batch --with-colons --list-secret-keys | awk -F: '$1 == "fpr" { print $10; exit }')
MFPR=${mfprs[0]:-}
[[ $MFPR =~ ^[0-9A-F]{40,64}$ ]] || die "no usable secret key for the medium"
install -d "$P/airootfs/usr/local/share/simurvan/medium"
gpg --homedir "$MGPG" --batch --export "$MFPR" >"$P/airootfs/usr/local/share/simurvan/medium/key.gpg"
[[ -s $P/airootfs/usr/local/share/simurvan/medium/key.gpg ]] || die "cannot export the medium's public key"

S="$P/airootfs/usr/local/share/simurvan"
install -d "$S/packages" "$S/pkgs" "$S/rootfs"
cp "$ROOT/installer/packages/base.txt" "$S/packages/base.txt"
cp -r "$ROOT/installer" "$S/installer"
# The simurvan repository section for the new system's pacman.conf.
install -Dm755 "$ROOT/packaging/pacman-repo.sh" "$S/packaging/pacman-repo.sh"
install -Dm755 "$ROOT/packaging/pacman-fetch.sh" "$S/packaging/pacman-fetch.sh"
install -Dm644 "$ROOT/packaging/repo.conf" "$S/packaging/repo.conf"

# simurvan itself goes into the new system as its package, built here from
# the same binary (packaging/build-packages.sh; files: packaging/stage.sh).
# Simurvan's Quickshell (ADR 0015), Hyprland (ADR 0038), Plymouth and greetd
# (ADR 0049), Simurvan's Neovim (ADR 0235), the Yaru icon theme (ADR
# 0236) and yay (ADR 0362): the published
# file when its version is in the repository (one set of bytes everywhere,
# signature checked against the repository key), otherwise built here
# against the snapshot's libraries.
# shellcheck source=../packaging/repo.conf disable=SC1091
source "$ROOT/packaging/repo.conf"
# shellcheck source=../packaging/signature.sh disable=SC1091
source "$ROOT/packaging/signature.sh"
mkdir -p "$S/pkgs"
# curl retries a timeout or a 5xx (bounded); a 404 means not published.
own_get() { curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o "$1" "$2"; }
own_extra=()
own_cached=()
own_pkg() { # own_pkg NAME CACHE_DIR: published, cached, or to be built (own_extra)
    local name=$1 cache=$2 ver file gnupg
    ver=$(bash -c '. "$1"; echo "$pkgver-$pkgrel"' _ "$ROOT/packaging/$name/PKGBUILD")
    file=$name-$ver-x86_64.pkg.tar.zst
    if own_get "$WORK/$name.pkg" "$REPO_URL/$REPO_CHANNEL/$file" &&
        own_get "$WORK/$name.pkg.sig" "$REPO_URL/$REPO_CHANNEL/$file.sig"; then
        gnupg=$(mktemp -d)
        gpg --homedir "$gnupg" --batch --quiet --import "$ROOT/packaging/simurvan-keyring/simurvan.asc" 2>/dev/null
        # One good signature by a key of REPO_TRUSTED_FPRS, not expired
        # or revoked (packaging/signature.sh): gpg exits 0 for those, and
        # the package goes into the image without its signature.
        if sigerr=$(export GNUPGHOME=$gnupg && sig_verify "$WORK/$name.pkg.sig" "$WORK/$name.pkg"); then
            install -m644 "$WORK/$name.pkg" "$S/pkgs/$file"
            say "using the published $file (signed by $sigerr)"
        else
            gpgconf --homedir "$gnupg" --kill all 2>/dev/null || :
            rm -rf -- "$gnupg"
            die "the published $file does not match its signature: $sigerr"
        fi
        gpgconf --homedir "$gnupg" --kill all 2>/dev/null || :
        rm -rf -- "$gnupg"
    elif [[ -n $cache && -s $cache/$file ]]; then
        # Built by an earlier run from this PKGBUILD on this snapshot.
        install -m644 "$cache/$file" "$S/pkgs/$file"
        say "using $file built by an earlier run (cache $cache)"
    else
        own_extra+=("--$name")
        [[ -z $cache ]] || own_cached+=("$cache/$file")
    fi
}
own_pkg quickshell "${SIMURVAN_QUICKSHELL_CACHE:-}"
own_pkg hyprland "${SIMURVAN_HYPRLAND_CACHE:-}"
own_pkg plymouth "${SIMURVAN_PLYMOUTH_CACHE:-}"
own_pkg greetd "${SIMURVAN_GREETD_CACHE:-}"
own_pkg simurvan-nvim "${SIMURVAN_NVIM_CACHE:-}"
own_pkg yaru-icon-theme "${SIMURVAN_YARU_CACHE:-}"
own_pkg yay "${SIMURVAN_YAY_CACHE:-}"

say "building the simurvan packages${own_extra[*]:+ (and ${own_extra[*]#--})}"
"$ROOT/packaging/build-packages.sh" "$S/pkgs" --bin "$BIN" "${own_extra[@]}"
for f in "${own_cached[@]}"; do
    install -d "${f%/*}"
    install -m644 "$S/pkgs/${f##*/}" "$f" || die "no ${f##*/} was built"
done
compgen -G "$S/pkgs/simurvan-[0-9]*.pkg.tar.*" >/dev/null || die "no simurvan package was built"
compgen -G "$S/pkgs/simurvan-keyring-*.pkg.tar.*" >/dev/null || die "no simurvan-keyring package was built"
compgen -G "$S/pkgs/quickshell-*.pkg.tar.*" >/dev/null || die "no quickshell package was built"
compgen -G "$S/pkgs/hyprland-*.pkg.tar.*" >/dev/null || die "no hyprland package was built"
compgen -G "$S/pkgs/plymouth-[0-9]*.pkg.tar.*" >/dev/null || die "no plymouth package was built"
compgen -G "$S/pkgs/greetd-[0-9]*.pkg.tar.*" >/dev/null || die "no greetd package was built"
compgen -G "$S/pkgs/simurvan-nvim-[0-9]*.pkg.tar.*" >/dev/null || die "no simurvan-nvim package was built"
compgen -G "$S/pkgs/yaru-icon-theme-[0-9]*.pkg.tar.*" >/dev/null || die "no yaru-icon-theme package was built"
compgen -G "$S/pkgs/yay-[0-9]*.pkg.tar.*" >/dev/null || die "no yay package was built"

say "fetching Vazirmatn and Libron (OFL-1.1)"
"$ROOT/iso/fetch-fonts.sh" "$S/rootfs/usr/local/share/fonts"

# The installed system's Limine is the snapshot's, and only the version
# snapshot.conf pins (ADR 0021): the one tests/limine/probe.sh proved.
say "checking the snapshot's limine against the pin"
(
    # shellcheck source=../packaging/snapshot.conf disable=SC1091
    source "$ROOT/packaging/snapshot.conf"
    db=$WORK/limine-check-extra.db
    for host in "$ARCHIVE_URL" $ARCHIVE_MIRRORS; do
        curl -fsSL --retry 3 -o "$db" "$host/$SNAPSHOT/extra/os/x86_64/extra.db" && break
        rm -f -- "$db"
    done
    [[ -s $db ]] || die "cannot read extra.db of $SNAPSHOT"
    have=$(tar -tzf "$db" | sed -n 's|^\(\./\)\{0,1\}limine-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
    [[ $have == "$LIMINE" ]] || die "$SNAPSHOT has limine ${have:-none}, but snapshot.conf pins $LIMINE"
    say "limine $have, as pinned"
)

# mkarchiso's pacstrap reads this machine's package cache: fill it first
# (ADR 0019), so a live mirror missing one signature falls back to the
# archive instead of failing the build. Same configuration as mkarchiso.
say "downloading the ISO's packages"
mapfile -t iso_pkgs < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$P/packages.x86_64" | grep -v '^$')
((${#iso_pkgs[@]})) || die "$P/packages.x86_64 lists no packages"
# The whole dependency closure, not only what this build machine lacks:
# a package already installed here (openssl in the CI image, 2026-12-02)
# is not in the cache, so pacstrap would download it from a live mirror
# with no archive fallback. An empty local database with this machine's
# sync databases (the snapshot's, packaging/use-snapshot.sh) resolves
# every package as missing; the downloads still land in the shared cache.
fetchdb=$WORK/fetch-db
rm -rf -- "$fetchdb"
install -d "$fetchdb/local"
cp -a /var/lib/pacman/sync "$fetchdb/sync"
compgen -G "$fetchdb/sync/*.db" >/dev/null || die "this machine has no synced package databases"
bash "$ROOT/packaging/pacman-fetch.sh" --config "$P/pacman.conf" --dbpath "$fetchdb" "${iso_pkgs[@]}"
rm -rf -- "$fetchdb"

# Two passes of mkarchiso, so the manifest can cover the root image it
# makes. mkarchiso runs each stage once and marks it done in its work
# directory: the first pass is told the image stage is done and builds
# everything up to it; the manifest of the ISO's tree goes in; the second
# pass finds every other stage done and only writes the image.
# A valid GPT (2026-12-01, learned from the third-party distro's ISO docs).
# mkarchiso gives an ISO that also boots through BIOS an invalid one
# (-isohybrid-gpt-basdat: the MBR first, a GPT behind it that firmware does
# not take). UEFI firmware then reaches the boot files only through El
# Torito, as a CD image, and some firmware offers no CD image on a USB disk
# that reports itself as fixed (fast sticks, USB SSDs): the stick is missing
# from the boot menu. -appended_part_as_gpt gives the protective MBR and a
# valid GPT, as other distributions ship; a few BIOS-only machines from about
# 2011 refuse such a disk in legacy mode and boot it in UEFI mode.
MKARCHISO=$WORK/mkarchiso
cp -- "$(command -v mkarchiso)" "$MKARCHISO"
python3 - "$MKARCHISO" <<'PY' || die "cannot give mkarchiso a valid GPT (did archiso change _make_efi_xorrisofs_options?)"
import re, sys
p = sys.argv[1]
s = open(p).read()
pat = re.compile(
    r"(?P<i>[ \t]*)# shellcheck disable=SC2076\n[ \t]*if \[\[ ! \" \$\{bootmodes\[\*\]\} \" =~ ' bios\.syslinux ' \]\]; then\n"
    r"[ \t]*# Use valid GPT if BIOS booting support will not be required\n"
    r"(?:[ \t]*(?:#.*|xorrisofs_options\+=\('-appended_part_as_gpt'\)|else)\n)*?"
    r"[ \t]*xorrisofs_options\+=\('-isohybrid-gpt-basdat'\)\n[ \t]*fi\n")
s2, n = pat.subn(lambda m: m.group("i") + "xorrisofs_options+=('-appended_part_as_gpt')  # Simurvan: a valid GPT\n", s)
if n != 1:
    sys.exit(1)
open(p, "w").write(s2)
PY
grep -q "'-appended_part_as_gpt')  # Simurvan" "$MKARCHISO" || die "mkarchiso was not changed"

say "running mkarchiso, pass 1: the ISO's files (this takes a while)"
mkdir -p -- "$OUT" "$WORK/work"
touch -- "$WORK/work/iso._build_iso_image"
bash "$MKARCHISO" -v -w "$WORK/work" -o "$OUT" "$P"
T=$WORK/work/iso
[[ -s $T/arch/x86_64/airootfs.sfs && -e $WORK/work/base._prepare_airootfs_image ]] ||
    die "mkarchiso's first pass did not leave the ISO's tree in $T (did archiso change its stages?)"
if find "$OUT" -maxdepth 1 -name 'simurvan-*.iso' -newer "$WORK/work/iso._build_iso_image" | grep -q .; then
    die "mkarchiso's first pass wrote an ISO; it must stop before the image"
fi

# The ISO's UEFI loader becomes Limine (ADR 0021, amendment of
# 2026-12-01): the exact binary snapshot.conf pins, from the live system's
# limine package, in the ESP image firmware starts and in the ISO's tree.
say "putting Limine in place of systemd-boot"
A=$WORK/work/x86_64/airootfs
mapfile -t lim < <(find "$A/var/lib/pacman/local" -maxdepth 1 -type d -name 'limine-[0-9]*' -printf '%f\n')
(
    # shellcheck source=../packaging/snapshot.conf disable=SC1091
    source "$ROOT/packaging/snapshot.conf"
    ((${#lim[@]} == 1)) && [[ ${lim[0]#limine-} == "$LIMINE" ]] ||
        die "the live system has ${lim[*]:-no limine}, but snapshot.conf pins limine $LIMINE"
    # The config hash is enrolled by that same package's own program (ADR
    # 0147), run here: this machine is on the snapshot too.
    v=$("$A/usr/bin/limine" version --version-only 2>/dev/null) || v=''
    [[ $v == "${LIMINE%-*}" ]] ||
        die "the live system's $A/usr/bin/limine says version '${v:-nothing}', not ${LIMINE%-*} (snapshot.conf pins $LIMINE)"
)
"$ROOT/iso/limine-iso.sh" "$T" "$WORK/work/efiboot.img" "$A/usr/share/limine" \
    "$ROOT/system/usr/share/simurvan/boot/limine.png" "$A/usr/bin/limine"

# The system image (ADR 0027 decision 3): an install unpacks it, needing no
# network. In the ISO's tree, so the signed manifest below covers it.
# SIMURVAN_ISO_IMAGE=0 builds an ISO without it (installs then download).
if [[ ${SIMURVAN_ISO_IMAGE:-1} != 0 ]]; then
    say "building the system image"
    # What the ISO holds beyond its tree: the ESP image xorriso appends,
    # counted when make-image.sh decides whether the block image fits (ADR 0088).
    efi_bytes=$(stat -c %s -- "$WORK/work/efiboot.img") || die "no ESP image at $WORK/work/efiboot.img"
    SIMURVAN_ISO_EXTRA_BYTES=$efi_bytes SIMURVAN_ISO_COMPRESSION=$ISO_COMPRESSION "$ROOT/iso/make-image.sh" "$A" "$T" "$INSTALLER" \
        "$ROOT/installer/packages/base.txt" "$P/pacman.conf" "$WORK" "$S/pkgs"
fi

# What this build is (ADR 0037), on the medium where the signed manifest
# covers it: packaging/release-iso.sh signs and publishes only release.
install -d "$T/simurvan"
printf 'compression=%s\nlive-root=%s\nimage=zstd-%s\n' "$ISO_COMPRESSION" "$SFS_COMP" "$IMAGE_ZSTD_LEVEL" \
    >"$T/simurvan/build-profile"

say "writing the medium's manifest"
install -d "$T/simurvan"
rm -f -- "$T/simurvan/medium.sha256" "$T/simurvan/medium.sha256.sig"
"$INSTALLER" --medium-manifest "$T" >"$WORK/medium.sha256"
install -m644 "$WORK/medium.sha256" "$T/simurvan/medium.sha256"
gpg --homedir "$MGPG" --batch --quiet --local-user "$MFPR" --detach-sign \
    --output "$T/simurvan/medium.sha256.sig" "$T/simurvan/medium.sha256" ||
    die "cannot sign the medium's manifest"
# The secret key is not needed again: it leaves the work directory now.
forget_medium_key
say "$(wc -l <"$T/simurvan/medium.sha256") files, signed by $MFPR"

say "running mkarchiso, pass 2: the image"
rm -f -- "$WORK/work/iso._build_iso_image" "$WORK/work/build._build_buildmode_iso"
bash "$MKARCHISO" -v -w "$WORK/work" -o "$OUT" "$P"

iso=$(find "$OUT" -maxdepth 1 -name 'simurvan-*.iso' -newer "$WORK/medium.sha256" -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2-)
[[ -n $iso ]] || die "mkarchiso finished but no new ISO was found in $OUT"

# A stick written from it has a GPT firmware takes (see above).
[[ $(blkid --probe --match-tag PTTYPE --output value "$iso" 2>/dev/null) == gpt ]] ||
    die "the ISO's partition table is not a valid GPT (blkid reads $(blkid --probe --match-tag PTTYPE --output value "$iso" 2>/dev/null || echo nothing))"

# The ISO, read back, passes the check the live system will run on it.
say "checking the ISO as the live system will"
rm -rf -- "$WORK/readback"
install -d "$WORK/readback"
bsdtar -xf "$iso" -C "$WORK/readback"
verified=$("$INSTALLER" --medium-verify "$WORK/readback" "$P/airootfs/usr/local/share/simurvan/medium/key.gpg") ||
    die "the ISO does not pass its own medium check"
say "$verified"
# ADR 0146: signed with the release key, the medium must read as the
# release medium to the installer it carries (its compiled-in fingerprint
# is repo.conf's); with any other key, never.
if [[ $MFPR == "$RELEASE_PRIMARY_FPR" ]]; then
    grep -qF "signed by Simurvan's release key $RELEASE_PRIMARY_FPR" <<<"$verified" ||
        die "the medium is signed by the release key, but its installer does not call it the release medium: $verified"
elif ! grep -qF "but signed by $MFPR, which is not Simurvan's release key" <<<"$verified"; then
    die "the medium is signed by $MFPR, not the release key, but its installer does not say so: $verified"
fi
# What the ISO shows while it starts (ADR 0026): Simurvan's entries, no
# menu, and a live system that calls itself Simurvan with its boot screen.
R=$WORK/readback
# Every command the medium and rescue-shell hooks run is in the live
# initramfs: mkinitcpio's busybox lacks some (run 46669241843: no date, no
# tr, and the medium search ended before the stick appeared).
# lsinitcpio is not on the build host, and bsdtar reads only the first
# archive: archiso's microcode hook puts an uncompressed early cpio (CPU
# microcode) in front of the main one (run 46682624161 saw no sh), which
# archiso compresses with xz (run 46686639887: no zstd frame found).
# Try the start, then every place a newc, xz, zstd, gzip or lz4 stream
# starts, and take the first listing that holds init and busybox.
img=$R/arch/boot/x86_64/initramfs-linux.img
ilist=
offs=$(LC_ALL=C grep -obUaP '070701|\xfd7zXZ\x00|\x28\xb5\x2f\xfd|\x1f\x8b\x08|\x02\x21\x4c\x18' -- "$img" | cut -d: -f1 | sort -nu)
for off in 0 $offs; do
    l=$(tail -c +$((off + 1)) -- "$img" | bsdtar -tf - 2>/dev/null | sed 's|^\./||') || true
    if grep -qx 'init' <<<"$l" && grep -qE '^(usr/)?bin/busybox$' <<<"$l"; then
        ilist=$l
        break
    fi
done
[[ -n $ilist ]] || die "cannot find the main archive (init, busybox) in the live initramfs ($(wc -w <<<"$offs") stream starts tried; first archive: $(bsdtar -tf "$img" 2>&1 | head -3 | paste -sd" "); head: $(head -c 8 -- "$img" | od -An -tx1 | tr -d "\n"))"
for c in sh mount umount mkdir sleep find losetup blkid lsblk mountpoint blockdev readlink modprobe dmesg tail cat; do
    grep -qE "^(usr/)?s?bin/$c\$" <<<"$ilist" || die "the live initramfs has no $c, which hooks/simurvan-medium or simurvan-shell runs"
done
for c in date tr; do
    if ! grep -qE "^(usr/)?s?bin/$c\$" <<<"$ilist" && grep -qE "(^|[^a-z_.-])$c( |\$)" \
        "$P/airootfs/etc/initcpio/hooks/simurvan-medium" "$P/airootfs/etc/initcpio/hooks/simurvan-shell"; then
        die "a Simurvan initcpio hook runs $c, which the live initramfs does not have"
    fi
done
# UEFI starts Limine (ADR 0021): the pinned binaries, Simurvan's two
# entries from iso/profile/efiboot, nothing of systemd-boot; in the tree and
# in the ESP image firmware starts.
lconf=$R/EFI/BOOT/limine.conf
[[ -f $lconf && ! -e $R/loader ]] || die "the ISO's tree does not start Limine (limine.conf missing or loader/ left)"
x64=$(find "$R/EFI/BOOT" -maxdepth 1 -iname 'BOOTX64.EFI' -print -quit)
# The hash chain (ADR 0147), read from the ISO itself: each Limine binary is
# the pinned one but for the enrolled BLAKE2b, which is limine.conf's, and
# every file limine.conf names is pinned by its own BLAKE2b.
# shellcheck source=limine-hash.sh disable=SC1091
source "$ROOT/iso/limine-hash.sh"
lconf_b2=$(limine_b2 "$lconf") || die "cannot hash the ISO's limine.conf"
[[ -n $x64 ]] || die "the ISO has no EFI/BOOT/BOOTX64.EFI"
while IFS= read -r -d '' b; do
    name=${b##*/}
    limine_same_but_enrolled "$b" "$A/usr/share/limine/${name^^}" || die "the ISO's EFI/BOOT/$name is not the pinned Limine"
    [[ $(limine_enrolled "$b") == "$lconf_b2" ]] ||
        die "the ISO's EFI/BOOT/$name does not hold limine.conf's BLAKE2b (enrolled: $(limine_enrolled "$b" || echo none))"
done < <(find "$R/EFI/BOOT" -maxdepth 1 -iname 'BOOT*.EFI' -print0)
pinned=$(limine_conf_pinned "$lconf" "$R") || die "the ISO's limine.conf does not pin what it loads: $pinned"
say "Limine's config hash enrolled (${lconf_b2:0:16}…), $pinned files pinned by their BLAKE2b"
{ grep -qx 'timeout: 1' "$lconf" && grep -qx 'quiet: yes' "$lconf"; } || die "the ISO's Limine shows a menu (ADR 0026)"
[[ $(grep '^/' "$lconf" | paste -sd'|') == '/Simurvan|/Simurvan, with a screen reader' ]] ||
    die "the ISO's Limine entries are not Simurvan's two: $(grep '^/' "$lconf" | paste -sd' ')"
[[ $(grep -c '^    cmdline: archisobasedir=arch archisosearchuuid=[0-9-]* quiet splash ' "$lconf") == 1 &&
    $(grep -c '^    cmdline: archisobasedir=arch archisosearchuuid=[0-9-]* fbcon=nodefer accessibility=on' "$lconf") == 1 ]] ||
    die "the ISO's Limine entries lack archiso's parameters"
if grep -niE 'arch ?linux|install medium' "$lconf" "$R/boot/syslinux"/*.cfg; then
    die "the ISO's boot entries still name Arch"
fi
esp_off=$(sfdisk -d -- "$iso" | awk -F'[=,]' 'tolower($0) ~ /type=(ef|c12a7328-f81f-11d2-ba4b-00a0c93ec93b)/ { gsub(/ /, "", $2); print $2 * 512; exit }')
[[ $esp_off =~ ^[0-9]+$ ]] || die "no EFI system partition in the ISO's partition table"
for f in "EFI/BOOT/${x64##*/}" EFI/BOOT/limine.conf limine/simurvan.png arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img; do
    { MTOOLS_SKIP_CHECK=1 mtype -i "$iso@@$esp_off" "::/$f" >"$WORK/esp-file" 2>/dev/null &&
        cmp -s "$WORK/esp-file" "$R/$f"; } || die "the ISO's ESP holds a different /$f than its tree"
done
if MTOOLS_SKIP_CHECK=1 mdir -i "$iso@@$esp_off" ::/loader >/dev/null 2>&1; then
    die "systemd-boot's loader/ is still in the ISO's ESP"
fi
rm -f -- "$WORK/esp-file"
sfs=$R/arch/x86_64/airootfs.sfs
# The live root the medium makes (ADR 0089, iso/live-root.sh): airootfs.sfs
# alone, or, when the medium carries the block image, airootfs.sfs as the
# live system's layer over the image's root. Then a file the layer leaves to
# the image is read from the live root mkarchiso built ($A), which
# live-layer.py held byte for byte, mode and owner to the image's copy.
# shellcheck source=live-root.sh disable=SC1091
source "$ROOT/iso/live-root.sh"
from_image=$WORK/live-from-image.list
if [[ -e $R/$LIVE_LAYER_MARK || -e $R/$LIVE_LAYER_IMAGE ]]; then
    [[ -f $R/$LIVE_LAYER_MARK && -f $R/$LIVE_LAYER_IMAGE ]] ||
        die "the medium carries the block image without the live root on it, or the other way round (ADR 0089): one copy of the root, both or neither"
    [[ $(cat -- "$R/$LIVE_LAYER_MARK") == "$LIVE_LAYER_IMAGE $LIVE_LAYER_SUBVOL" ]] ||
        die "the medium's $LIVE_LAYER_MARK does not name $LIVE_LAYER_IMAGE $LIVE_LAYER_SUBVOL: $(head -c 200 -- "$R/$LIVE_LAYER_MARK")"
    for f in "$LIVE_LAYER_MARK" "$LIVE_LAYER_IMAGE" arch/x86_64/airootfs.sfs; do
        grep -qF "  $f" "$R/simurvan/medium.sha256" || die "$f is not in the medium's manifest"
    done
    [[ -s $from_image ]] || die "the live root stands on the block image, but the build has no list of what it reads from it"
    # The layer's whiteouts are overlayfs's: character devices 0:0.
    # Counted apart and checked as numbers: an arithmetic error inside this
    # block would end it without set -e stopping the build (ADR 0088).
    lls=$(unsquashfs -lls "$sfs" 2>/dev/null) || die "cannot list the live layer $sfs"
    wo=$(awk '$1 ~ /^c/ && !($3 == "0," && $4 == "0") { n++ } END { print n + 0 }' <<<"$lls")
    hidden=$(awk '$1 ~ /^c/ { n++ } END { print n + 0 }' <<<"$lls")
    lbytes=$(stat -c %s -- "$sfs") || die "cannot measure $sfs"
    [[ $wo =~ ^[0-9]+$ && $hidden =~ ^[0-9]+$ && $lbytes =~ ^[0-9]+$ ]] || die "cannot count the live layer's whiteouts"
    [[ $wo == 0 ]] || die "the live layer holds $wo character devices that are not whiteouts (0:0)"
    say "the live root stands on the block image: $(wc -l <"$from_image") files from it, $hidden of its paths hidden, the layer $((lbytes >> 20)) MiB"
else
    from_image=/dev/null
    say "the live root is airootfs.sfs alone (the medium carries no block image)"
fi
live() { live_cat "$sfs" "$A" "$from_image" "$1"; }
live etc/os-release | grep -qx 'PRETTY_NAME="Simurvan"' || die "the live system's os-release is not Simurvan's (80-simurvan-live.hook)"
live etc/issue | grep -q '^Simurvan ' || die "the live system's /etc/issue is not Simurvan's"
live etc/hostname | grep -qx simurvan || die "the live system's host name is not simurvan"
live etc/plymouth/plymouthd.conf | grep -qx 'Theme=simurvan' || die "the live system's boot screen is not Simurvan's"
live etc/plymouth/plymouthd.conf | grep -qx 'UseSimpledrm=2' ||
    die "the live system's Plymouth waits 8 s, or for the GPU driver, before it draws on the firmware's framebuffer (UseSimpledrm=2, live-identity)"
live etc/plymouth/plymouthd.conf | grep -qx 'DeviceScale=1' ||
    die "the live system's Plymouth scales the Simurgh up on a HiDPI screen (DeviceScale=1, live-identity)"
for f in etc/systemd/system/plymouth-quit.service.d/simurvan-installer.conf etc/systemd/system/plymouth-quit-wait.service.d/simurvan-installer.conf; do
    live "$f" | grep -qx 'ConditionKernelCommandLine=!splash' ||
        die "the live system quits the Simurgh when the boot ends, not at the installer's first frame ($f)"
done
live etc/systemd/system/simurvan-boot-screen.service | grep -qx 'ExecStart=/usr/local/lib/simurvan/boot-screen watch' ||
    die "the live system's boot screen has no way back to the console (simurvan-boot-screen.service)"
live usr/local/lib/simurvan/boot-screen | grep -q '^handover()' ||
    die "the live system's installer cannot take the screen from the Simurgh (usr/local/lib/simurvan/boot-screen)"
live usr/local/lib/simurvan/boot-screen | grep -q 'quit --retain-splash' ||
    die "the live system's handover quits Plymouth plainly (a deactivated Plymouth dumps its details onto the console) (usr/local/lib/simurvan/boot-screen)"
# The live system's Plymouth is Arch's (no CLOSEFB): every quit removes the
# framebuffer it shows, so the handover deactivates it and puts the
# console's framebuffer on the screen first (plymouth deactivate,
# console-text with /dev/fb0), or the screen is black between the Simurgh
# and the night (PR #170's ISO E2E runs).
live usr/local/lib/simurvan/boot-screen | grep -qF ' deactivate >/dev/null' ||
    die "the live system's handover quits Plymouth with its frame on the screen (a black frame): no plymouth deactivate first (usr/local/lib/simurvan/boot-screen)"
live usr/local/lib/simurvan/console-text | grep -q 'FBIOPUT_VSCREENINFO' ||
    die "the live system's console-text cannot put the console's framebuffer on the screen (usr/local/lib/simurvan/console-text)"
live usr/local/lib/simurvan/console-text | grep -q 'KDSETMODE' ||
    die "the live system cannot give tty1 back to the text console after the Simurgh (usr/local/lib/simurvan/console-text)"
live_lls "$sfs" "$A" "$from_image" usr/bin/python3 | grep -q ' squashfs-root/usr/bin/python3$' ||
    die "the live system lacks /usr/bin/python3 (console-text needs it)"
# mkarchiso gives the live root's files their modes only through
# profiledef.sh's file_permissions: a program missing there is no program
# on the ISO, and the handover's night (console-night) exited 126
# unpainted, a black frame between the Simurgh and the night (audit
# LOGIN-BLACK, ISO E2E run 48456712687).
for f in usr/local/lib/simurvan/boot-screen usr/local/lib/simurvan/console-text \
    usr/share/simurvan/bin/console-night usr/share/simurvan/bin/console-font usr/local/bin/simurvan-installer; do
    live_lls "$sfs" "$A" "$from_image" "$f" | grep -qE "^-rwx.* squashfs-root/$f\$" ||
        die "the live system's /$f is not a program (iso/profile/profiledef.sh file_permissions)"
done
live usr/share/plymouth/themes/simurvan/simurvan.script | grep -q 'Image("simurgh.png")' || die "Simurvan's Plymouth theme is not on the live system"
live usr/share/plymouth/themes/simurvan/simurgh.png | cmp -s - "$ROOT/system/usr/share/simurvan/boot/plymouth/simurgh.png" ||
    die "the live system's Simurgh is not the committed one"
# The logo is not GPL: its licence travels with every copy of it, the
# installer's half-block Simurgh included (docs/assets/simurgh/LICENSE).
live usr/share/plymouth/themes/simurvan/LICENSE | cmp -s - "$ROOT/docs/assets/simurgh/LICENSE" ||
    die "the live system lacks the Simurgh's licence (docs/assets/simurgh/LICENSE)"
for f in usr/share/hwdata/pci.ids usr/bin/smartctl; do
    live_lls "$sfs" "$A" "$from_image" "$f" | grep -q " squashfs-root/$f\$" ||
        die "the live system lacks /$f (the hardware report needs it)"
done
if live etc/pacman.d/hooks/80-simurvan-live.hook >/dev/null; then
    die "the build-time hook 80-simurvan-live.hook was left on the live system"
fi
# The live initramfs is small enough for firmware with a fragmented memory
# map (ADR 0035): Limine needs one free block of its size, and without it
# the kernel starts with no initramfs, a panic that looks like a bad stick.
# Its budgets are the sizes measured in run 47002518049 with room for a
# kernel or microcode update (50,177,215 bytes, 88,105,331 unpacked; both
# are in memory while the kernel unpacks it). A change that grows it past
# them adds something the live system does not need this early, or moves
# the budget in the ADR with the reason.
LIVE_INITRAMFS_BUDGET=$((56 << 20))
LIVE_UNPACKED_BUDGET=$((96 << 20))
isize=$(stat -c %s -- "$img")
((isize <= LIVE_INITRAMFS_BUDGET)) ||
    die "the live initramfs is $isize bytes, over its budget of $LIVE_INITRAMFS_BUDGET (ADR 0035): see what grew with lsinitcpio -a"
# The main archive is zstd (archiso.conf): the kernel unpacks it on every
# live boot, several times faster than releng's xz.
[[ $(od -An -tx1 -j "$off" -N 4 -- "$img" | tr -d ' \n') == 28b52ffd ]] ||
    die "the live initramfs's main archive is not zstd (ADR 0035)"
early=$(bsdtar -tf "$img" 2>/dev/null | sed 's|^\./||') || true
for vendor in GenuineIntel AuthenticAMD; do
    grep -qx "kernel/x86/microcode/$vendor.bin" <<<"$early" ||
        die "the live initramfs's early archive lacks $vendor microcode"
done
inall=$(printf '%s\n%s\n' "$early" "$ilist")
# One reader, no pipe: a reader that stops early would end the build with
# SIGPIPE under pipefail (run 46995760297, exit 141).
kver=$(awk -F/ '/^usr\/lib\/modules\/[^/]+\/kernel\// { print $4; exit }' <<<"$inall")
[[ -n $kver ]] || die "the live initramfs holds no kernel modules"
kbuiltin=$(live "usr/lib/modules/$kver/modules.builtin")
[[ -n $kbuiltin ]] || die "the live system has no modules.builtin for $kver"
# has_module NAME: the module's file is in the live initramfs, or it is
# built into the kernel.
has_module() {
    grep -qE "/$1\.ko(\.(zst|xz|gz))?\$" <<<"$inall" || grep -qE "/$1\.ko\$" <<<"$kbuiltin"
}
# What reaches the medium and the live root, and a keyboard for the rescue
# shell, however the medium is attached.
for mod in squashfs overlay btrfs loop dm-snapshot isofs vfat exfat ntfs3 ext4 udf sr_mod sd_mod usb-storage uas \
    ahci nvme virtio_blk virtio_scsi xhci-pci ehci-pci mmc_block sdhci-pci usbhid hid-generic atkbd simpledrm bochs; do
    has_module "$mod" || die "the live initramfs lacks $mod (ADR 0035)"
done
# What the live system does not need before its root: network boot (its
# Ethernet, wireless and USB network drivers, their firmware and tools),
# every file system's mount helper, and GPU drivers and their firmware (the
# boot screen draws on the firmware's framebuffer through simpledrm, or on
# QEMU's standard VGA through bochs, which needs no firmware).
dropped=$(grep -E '/kernel/drivers/net/|^usr/lib/modules/[^/]+/kernel/net/ceph/|^usr/lib/firmware/(amdgpu|radeon|i915|xe|nvidia|nouveau|amdnpu|intel/vpu|rtl_nic|bnx2|bnx2x|tigon|qed)/|/kernel/drivers/gpu/drm/(amd|radeon|i915|xe|nouveau)/|^usr/bin/(curl|nbd-client|nfsmount|ipconfig|bcachefs|mount\.)' <<<"$inall" | head -n 5 | paste -sd' ') || true
[[ -z $dropped ]] || die "the live initramfs carries what it does not need before its root (ADR 0035): $dropped"
grep -qx 'usr/share/plymouth/themes/simurvan/simurvan.script' <<<"$ilist" ||
    die "the live initramfs lacks Simurvan's boot screen"
# The initramfs's Plymouth has no GPU driver to wait for: it draws on
# simpledrm from the start (live-identity, ADR 0070). Either spelling of
# the member's name: bsdtar fails on the one that is not there.
iply=$(tail -c +$((off + 1)) -- "$img" | bsdtar -xOf - etc/plymouth/plymouthd.conf ./etc/plymouth/plymouthd.conf 2>/dev/null) || true
grep -qx 'UseSimpledrm=2' <<<"$iply" ||
    die "the live initramfs's Plymouth does not draw on the firmware's framebuffer from the start at every size (UseSimpledrm=2)"
# Unpacked, it lives in the kernel's rootfs, a tmpfs of half the memory:
# on a 384 MiB machine releng's image did not fit ("Initramfs unpacking
# failed: write error", run 46990627685), and the live system never came up.
early_bytes=$(bsdtar -tvf "$img" 2>/dev/null | awk '{ s += $5 } END { print s + 0 }') || true
main_bytes=$(tail -c +$((off + 1)) -- "$img" | bsdtar -tvf - 2>/dev/null | awk '{ s += $5 } END { print s + 0 }') || true
unpacked=$((${early_bytes:-0} + ${main_bytes:-0}))
((main_bytes > 0)) || die "cannot read the sizes in the live initramfs's main archive"
((unpacked <= LIVE_UNPACKED_BUDGET)) ||
    die "the live initramfs unpacks to $unpacked bytes, over its budget of $LIVE_UNPACKED_BUDGET (ADR 0035): it must fit in half the memory of a small machine"
say "the live initramfs is $isize bytes ($((isize >> 20)) MiB of its $((LIVE_INITRAMFS_BUDGET >> 20)) MiB budget), $unpacked unpacked ($((unpacked >> 20)) MiB of $((LIVE_UNPACKED_BUDGET >> 20)) MiB): $(grep -c . <<<"$early") files unpacked as they are, $(grep -c . <<<"$ilist") compressed"
# The build profile on the medium is the one this build used, and the live
# root is compressed as it says (ADR 0037).
[[ $(cat "$R/simurvan/build-profile" 2>/dev/null) == "$(printf 'compression=%s\nlive-root=%s\nimage=zstd-%s' "$ISO_COMPRESSION" "$SFS_COMP" "$IMAGE_ZSTD_LEVEL")" ]] ||
    die "the ISO's simurvan/build-profile is not this $ISO_COMPRESSION build's: $(tr '\n' ' ' <"$R/simurvan/build-profile" 2>&1)"
live_comp=$(unsquashfs -s "$sfs" 2>/dev/null | awk '$1 == "Compression" { print $2; exit }')
[[ $live_comp == "$SFS_COMP" ]] ||
    die "the live root is compressed with ${live_comp:-nothing unsquashfs names}, not the $SFS_COMP of a $ISO_COMPRESSION build"
if [[ ${SIMURVAN_ISO_IMAGE:-1} != 0 ]]; then
    for f in root.tar.zst boot.tar.zst shared.list; do
        [[ -s $R/simurvan/image/$f ]] || die "the ISO lacks simurvan/image/$f"
    done
    # The driver cache (ADR 0045) beside the image, every file in the
    # signed manifest with its signature.
    [[ -s $R/simurvan/drivers/index.txt ]] || die "the ISO lacks simurvan/drivers/index.txt"
    while read -r kind _ file; do
        [[ $kind == package ]] || continue
        for f in "$file" "$file.sig"; do
            grep -qF "  simurvan/drivers/$f" "$R/simurvan/medium.sha256" ||
                die "simurvan/drivers/$f is not in the medium's manifest"
        done
    done <"$R/simurvan/drivers/index.txt"
fi
rm -rf -- "$WORK/readback"
# A release ISO must stay under an 8 GiB safety cap that catches a build
# that ran away (ADR 0045, amended 2026-12-18): it is published on
# archive.org, and the GitHub release holds only its .sha256, .sig and
# .download.md (ADR 0174). A fast build is larger and never released (ADR
# 0037); it must still fit the 3 GiB stick of the file-copy medium test
# (tests/e2e/medium-x86_64.sh).
size=$(stat -c %s -- "$iso")
verdict=$(iso_size_check "$ISO_COMPRESSION" "$size") || die "$verdict"
say "$verdict"
(cd "$OUT" && sha256sum "$(basename "$iso")" >"$(basename "$iso").sha256")
say "done: $iso"
cat "$iso.sha256"
