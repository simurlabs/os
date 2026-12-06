#!/usr/bin/env bash
# Simurvan installer (alpha).
#
#   ./install.sh --dry-run   show every step without changing anything
#   ./install.sh             install, asking for confirmation first
#   ./install.sh --yes       install without the confirmation prompt
#
# Safety rules this script follows:
#   * Nothing is changed until every preflight check passes.
#   * A snapshot of / is taken before the first change (when snapper exists).
#   * Every step is idempotent and recorded, so a re-run resumes safely.
#   * It never partitions, formats or touches the bootloader.

set -Eeuo pipefail
shopt -s inherit_errexit

INSTALLER_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly INSTALLER_DIR
VERSION="0.0.1-alpha"

# shellcheck source=lib/log.sh
source "$INSTALLER_DIR/lib/log.sh"
# shellcheck source=lib/preflight.sh
source "$INSTALLER_DIR/lib/preflight.sh"
# shellcheck source=lib/steps.sh
source "$INSTALLER_DIR/lib/steps.sh"

trap 'log_err "unexpected error on line $LINENO (exit $?)"' ERR

usage() {
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

ASSUME_YES=0
parse_args() {
    while (($#)); do
        case $1 in
            --dry-run) DRY_RUN=1 ;;
            -y | --yes) ASSUME_YES=1 ;;
            -h | --help) usage; exit 0 ;;
            --version) echo "$VERSION"; exit 0 ;;
            *) log_err "unknown option: $1"; usage >&2; exit 2 ;;
        esac
        shift
    done
}

# Read the package list, dropping comments and blank lines.
read_packages() {
    local line
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%%#*}
        line=${line//[[:space:]]/}
        [[ -n $line ]] && printf '%s\n' "$line"
    done <"$INSTALLER_DIR/packages/base.txt"
}

step_pre_snapshot() {
    if ! command -v snapper >/dev/null 2>&1 || ! sudo snapper -c root list >/dev/null 2>&1; then
        log_warn "no snapper root config yet; the first snapshot is taken after setup"
        return 0
    fi
    run sudo snapper -c root create --description "simurvan: before install" --cleanup-algorithm number
}

step_packages() {
    local -a pkgs
    mapfile -t pkgs < <(read_packages)
    run sudo pacman -S --needed --noconfirm "${pkgs[@]}"
}

# snapper for / in the layout `simurvan update` and `rollback` need: the
# snapshots in the separate subvolume @snapshots, mounted at /.snapshots by
# name (Arch wiki, Snapper: "Configuration of snapper and mount point").
step_snapper_config() {
    if sudo snapper -c root list >/dev/null 2>&1; then
        log_dim "snapper root config already exists"
        if [[ $(findmnt -no FSROOT /.snapshots 2>/dev/null) != /@snapshots ]]; then
            log_warn "/.snapshots is not the subvolume @snapshots: simurvan update and rollback will refuse to run (see simurvan doctor)"
        fi
        return 0
    fi
    if [[ $(findmnt -no FSROOT / 2>/dev/null) != /@ ]]; then
        log_err "/ is not the btrfs subvolume @; rollback needs the @ layout (install from the simurvan ISO)"
        return 1
    fi
    local dev uuid top
    dev=$(findmnt -nvo SOURCE /)
    uuid=$(findmnt -no UUID /)
    run sudo snapper -c root create-config /
    # create-config made a nested .snapshots inside @; snapshots must live
    # outside @ so replacing @ keeps them.
    run sudo btrfs subvolume delete /.snapshots
    top=$(mktemp -d)
    run sudo mount -t btrfs -o subvolid=5 -- "$dev" "$top"
    if [[ ! -d $top/@snapshots ]]; then
        run sudo btrfs subvolume create "$top/@snapshots"
    fi
    run sudo umount -- "$top"
    rmdir -- "$top"
    run sudo install -d -m 750 /.snapshots
    # Mounted first, by the very line fstab gets: a line for a subvolume
    # that cannot be mounted would stop the next boot in emergency mode
    # (audit SH-H2).
    local opts=rw,noatime,subvol=/@snapshots
    if ! mountpoint -q /.snapshots; then
        run sudo mount -t btrfs -o "$opts" -- "UUID=$uuid" /.snapshots
    fi
    if ! grep -qE '[[:space:]]/\.snapshots[[:space:]]' /etc/fstab; then
        append_fstab "UUID=$uuid	/.snapshots	btrfs	$opts	0 0"
    fi
    run sudo chmod 750 /.snapshots
    # Mount by name only: a restored @ is a new subvolume with a new id.
    run sudo sed -i -E '/[[:space:]]btrfs[[:space:]]/ { s/,subvolid=[0-9]+//g; s/subvolid=[0-9]+,//g }' /etc/fstab
}

append_fstab() {
    if ((DRY_RUN)); then
        log_dim "\$ append to /etc/fstab: $1"
        return 0
    fi
    printf '%s\n' "$1" | sudo tee -a /etc/fstab >/dev/null
}

# simurvan itself, as its package: the binary, the pacman hook that keeps a
# copy of /boot in every snapshot, the snapper filter that keeps undochange
# away from the update journal, and the boot service that finishes an
# update cut off by a crash (enabled by the package). Built from this
# checkout until the signed simurvan repository serves it.
step_simurvan() {
    if ! pacman -Q simurvan >/dev/null 2>&1; then
        local out
        out=$(mktemp -d)
        run sudo pacman -S --needed --noconfirm base-devel rust git
        run sudo "$INSTALLER_DIR/../packaging/build-packages.sh" "$out"
        if ((DRY_RUN)); then
            log_dim "\$ sudo pacman -U $out/simurvan-*.pkg.tar.zst"
        else
            run sudo pacman -U --noconfirm "$out"/simurvan-*.pkg.tar.*
        fi
    fi
    run sudo systemctl enable simurvan-update-recover.service
    run sudo simurvan boot backup
}

# The signed simurvan repository (packaging/repo.conf) in pacman.conf, in
# front of Arch's, so `simurvan update` gets simurvan from it from now on.
# pacman must trust its key first: simurvan-keyring, built with simurvan in
# the step before (or here, for a system that has simurvan without it).
step_repo() {
    if ! pacman -Q simurvan-keyring >/dev/null 2>&1; then
        local out
        out=$(mktemp -d)
        # Only the keyring: it is a key file, no Rust build needed.
        run sudo pacman -S --needed --noconfirm base-devel git
        run sudo "$INSTALLER_DIR/../packaging/build-packages.sh" "$out" --only simurvan-keyring
        run sudo pacman -U --noconfirm "$out"/simurvan-keyring-*.pkg.tar.*
    fi
    run sudo bash "$INSTALLER_DIR/../packaging/pacman-repo.sh" /etc/pacman.conf
}

step_post_snapshot() {
    run sudo snapper -c root create --description "simurvan: base installed" --cleanup-algorithm number
}

main() {
    parse_args "$@"
    log_info "Simurvan installer $VERSION$( ((DRY_RUN)) && printf ' (dry run)')"

    preflight_all || exit 1

    if ((!DRY_RUN && !ASSUME_YES)); then
        local answer
        read -r -p "Install Simurvan base on this machine? [y/N] " answer
        [[ $answer == [yY] || $answer == [yY][eE][sS] ]] || { log_info "nothing changed"; exit 0; }
    fi

    run_step pre-snapshot step_pre_snapshot "snapshot / before changing anything"
    run_step packages step_packages "install base packages"
    run_step snapper-config step_snapper_config "configure snapper for / (@snapshots)"
    run_step simurvan step_simurvan "install simurvan (update with undo, rollback, boot copy)"
    run_step repo step_repo "add the signed simurvan package repository"
    run_step post-snapshot step_post_snapshot "snapshot the freshly installed base"

    log_ok "done. Next: simurvan doctor"
}

# Allow tests to source this file without running main.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
