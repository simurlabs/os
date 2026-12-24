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
VERSION="0.1.0-alpha.2"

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
        # An if, not `[[ ]] &&`: a list ending in a comment must not make
        # the function fail (the dry run said FAIL; ADR 0224 left one).
        if [[ -n $line ]]; then printf '%s\n' "$line"; fi
    done <"$INSTALLER_DIR/packages/base.txt"
}

step_pre_snapshot() {
    if ! command -v snapper >/dev/null 2>&1 || ! ask_sudo snapper -c root list; then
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
# Each part is made only when it is missing, so a run cut off anywhere
# resumes (audit SH-11); the step is done only when /.snapshots is
# @snapshots, never because snapper's config exists.
#
# Every check that can refuse the step runs before anything is changed,
# and the new fstab is built and checked before that too (review of #285:
# a refusal used to leave a line commented out with no replacement). The
# new fstab replaces the old one in a single rename once @snapshots has
# mounted by its line, and before the nested .snapshots is deleted: fstab
# never names a subvolume that is gone (an old line for the nested one
# would stop the next boot in emergency mode). A step that fails after the
# rename puts the old fstab back while everything it names is still there;
# once the nested .snapshots it named is deleted, the new fstab, whose
# line has mounted, is the one that boots, and a re-run finishes the step.
step_snapper_config() {
    if [[ $(findmnt -no FSROOT / 2>/dev/null) != /@ || $(findmnt -no FSTYPE / 2>/dev/null) != btrfs ]]; then
        log_err "/ is not the btrfs subvolume @; rollback needs the @ layout (install from the simurvan ISO)"
        return 1
    fi
    local dev uuid top trial have_config=0 have=0 mounted_here=0
    dev=$(findmnt -nvo SOURCE /) || true
    uuid=$(findmnt -no UUID /) || true
    if [[ -z $dev || -z $uuid ]]; then
        log_err "the file system of / has no device or UUID to name in /etc/fstab; nothing was changed"
        return 1
    fi
    local opts=rw,noatime,subvol=/@snapshots
    local line="UUID=$uuid	/.snapshots	btrfs	$opts	0 0"
    local mounted_root
    mounted_root=$(findmnt -no FSROOT /.snapshots 2>/dev/null) || true
    if [[ $mounted_root != /@snapshots ]] && mountpoint -q /.snapshots; then
        log_err "/.snapshots is another file system or subvolume, not @snapshots; unmount it and run the installer again"
        return 1
    fi
    if ask_sudo snapper -c root list; then
        have_config=1
    fi
    # create-config makes a nested .snapshots inside @; snapshots must live
    # outside @ so replacing @ keeps them. It is deleted below only while it
    # is empty: snapshots already taken there are never thrown away.
    if ((have_config)) && [[ $mounted_root != /@snapshots ]] && nested_snapshots_subvolume; then
        # shellcheck disable=SC2016 # expanded by root's sh, not here
        if ! ask_sudo sh -c '[ -z "$(ls -A /.snapshots)" ]'; then
            log_err "/.snapshots is a subvolume inside @ that holds snapshots, which a rollback would destroy; move them into @snapshots (Arch wiki, Snapper) and run the installer again; nothing was changed"
            return 1
        fi
    fi
    # The fstab this step leaves: a line that mounts anything else at
    # /.snapshots (the nested .snapshots deleted below, a subvolume by id
    # alone) would be mounted at the next boot instead of @snapshots, or
    # fail and stop it in emergency mode, so it is kept as a comment; the
    # step's own line is added when missing; btrfs lines mount by name only
    # (a restored @ is a new subvolume with a new id). Built and checked
    # now, written last.
    local old new n had_fstab=0
    [[ ! -e $SIMURVAN_ROOT/etc/fstab ]] || had_fstab=1
    if ! old=$(fstab_now); then
        log_err "/etc/fstab could not be read; nothing was changed"
        return 1
    fi
    new=$(if [[ -n $old ]]; then printf '%s\n' "$old"; fi | fstab_for_snapshots "$uuid" "$dev" "$line")
    if ! fstab_check_snapshots "$uuid" "$dev" "$old" "$new"; then
        log_err "the new /etc/fstab did not check out (one /.snapshots line, @snapshots, every other line kept); nothing was changed"
        return 1
    fi
    local stale
    stale=$(fstab_other_snapshots_lines "$uuid" "$dev")
    for n in $stale; do
        log_warn "fstab line $n mounts something other than @snapshots at /.snapshots; it is kept as a comment and replaced"
    done

    local replaced=0 deleted=0
    if ((!have_config)); then
        run sudo snapper -c root create-config /
    fi
    if [[ $mounted_root != /@snapshots ]]; then
        top=$(scratch_dir)
        run sudo mount -t btrfs -o subvolid=5 -- "$dev" "$top"
        # The top level is unmounted however the create ends (audit
        # RX-IN-10): left mounted, it stayed until the next boot, and every
        # re-run mounted it once more.
        if [[ -d $top/@snapshots ]] || run sudo btrfs subvolume create "$top/@snapshots"; then
            have=1
        fi
        run sudo umount -- "$top"
        run rmdir -- "$top"
        if ((!have)); then
            log_err "btrfs could not create the subvolume @snapshots on $dev; /etc/fstab was not changed"
            return 1
        fi
        # Mounted once by the very line fstab gets, before fstab gets it: a
        # line for a subvolume that cannot be mounted would stop the next
        # boot in emergency mode (audit SH-H2).
        trial=$(scratch_dir)
        have=0
        if run sudo mount -t btrfs -o "$opts" -- "UUID=$uuid" "$trial"; then
            have=1
            run sudo umount -- "$trial"
        fi
        run rmdir -- "$trial"
        if ((!have)); then
            log_err "@snapshots does not mount as /etc/fstab would mount it; nothing was deleted and /etc/fstab was not changed"
            return 1
        fi
        if ! replace_fstab "$old" "$new"; then
            log_err "/etc/fstab could not be replaced; it is as it was, and nothing was deleted"
            return 1
        fi
        replaced=1
        if ((!have_config)) || nested_snapshots_subvolume; then
            if ! run sudo btrfs subvolume delete /.snapshots; then
                log_err "the nested .snapshots could not be deleted"
                snapshots_fstab_back "$old" "$stale" "$deleted" "$had_fstab"
                return 1
            fi
            deleted=1
        fi
        if ! run sudo install -d -m 750 /.snapshots; then
            log_err "/.snapshots could not be made"
            snapshots_fstab_back "$old" "$stale" "$deleted" "$had_fstab"
            return 1
        fi
    fi
    if ! mountpoint -q /.snapshots; then
        if ! run sudo mount -t btrfs -o "$opts" -- "UUID=$uuid" /.snapshots; then
            log_err "@snapshots could not be mounted at /.snapshots"
            ((!replaced)) || snapshots_fstab_back "$old" "$stale" "$deleted" "$had_fstab"
            return 1
        fi
        mounted_here=1
    fi
    if ((!DRY_RUN)) && [[ $(findmnt -no FSROOT /.snapshots 2>/dev/null) != /@snapshots ]]; then
        log_err "/.snapshots is not the subvolume @snapshots after mounting it"
        if ((mounted_here)); then run sudo umount -- /.snapshots || true; fi
        ((!replaced)) || snapshots_fstab_back "$old" "$stale" "$deleted" "$had_fstab"
        return 1
    fi
    run sudo chmod 750 /.snapshots
    # @snapshots was mounted already: fstab may still lack its line, or
    # keep a conflicting one.
    if ((!replaced)) && ! replace_fstab "$old" "$new"; then
        log_err "/etc/fstab could not be replaced; it is as it was"
        if ((mounted_here)); then run sudo umount -- /.snapshots || true; fi
        return 1
    fi
}

# snapshots_fstab_back OLD STALE DELETED HAD: after the snapper step
# replaced fstab and then failed: OLD goes back while everything it names
# is still there (no fstab at all when there was none: HAD is 0). When OLD has lines for something else at /.snapshots (STALE) and
# the nested .snapshots was deleted (DELETED is 1), the new fstab stays:
# OLD may name the subvolume that is gone, and the new line has mounted.
snapshots_fstab_back() {
    if (($3)) && [[ -n $2 ]]; then
        log_err "/etc/fstab keeps the line for @snapshots, which has mounted: the line it replaced may name the nested .snapshots that was deleted (the old fstab is /etc/fstab.simurvan-bak); run the installer again to finish"
        return 0
    fi
    local back=0
    if (($4)); then
        put_fstab "$1" && back=1
    else
        run sudo rm -f -- /etc/fstab && back=1
    fi
    if ((back)); then
        log_err "/etc/fstab is back as it was"
    else
        log_err "/etc/fstab could not be put back; the one before is /etc/fstab.simurvan-bak"
    fi
}

# nested_snapshots_subvolume: whether /.snapshots is a subvolume of its own
# inside @ (snapper's create-config makes one), not a mount: "a directory
# representing a subvolume has always inode number 256" (btrfs docs,
# Subvolumes, "Inode numbers"); a plain directory never has it.
nested_snapshots_subvolume() {
    ! mountpoint -q /.snapshots && [[ $(stat -c %i /.snapshots 2>/dev/null) == 256 ]]
}

# fstab_snapshots_lines UUID DEV WHICH: the numbers of fstab's lines, not
# comments, that mount something at /.snapshots, and which of them: ours
# (btrfs, the file system of / by UUID or device, the subvolume @snapshots
# by name) or other (anything else). A commented-out line is no line; no
# fstab file is no line; any other read error fails.
fstab_snapshots_lines() {
    local fstab=$SIMURVAN_ROOT/etc/fstab
    [[ -e $fstab ]] || return 0
    awk -v uuid="$1" -v dev="$2" -v which="$3" '
        $1 ~ /^#/ || $2 != "/.snapshots" { next }
        {
            src = $1
            if (toupper(src) ~ /^UUID=/) src = "UUID=" tolower(substr(src, 6))
            n = split($4, o, ",")
            named = 0
            for (i = 1; i <= n; i++) if (o[i] == "subvol=/@snapshots" || o[i] == "subvol=@snapshots") named = 1
            ours = $3 == "btrfs" && named && (src == "UUID=" tolower(uuid) || src == dev)
            if ((which == "ours") == ours) print NR
        }' "$fstab"
}

fstab_has_snapshots_line() { [[ -n $(fstab_snapshots_lines "$1" "$2" ours) ]]; }
fstab_other_snapshots_lines() { fstab_snapshots_lines "$1" "$2" other; }

# fstab_now: /etc/fstab as it is (nothing when there is none); fails when
# it is there and cannot be read.
fstab_now() {
    local fstab=$SIMURVAN_ROOT/etc/fstab
    [[ -e $fstab ]] || return 0
    cat -- "$fstab"
}

# fstab_for_snapshots UUID DEV LINE < FSTAB: FSTAB as the snapper step
# leaves it: a line that mounts something other than @snapshots at
# /.snapshots kept as a comment that says why, LINE added when no line
# mounts @snapshots there, and `subvolid=` dropped from btrfs lines. Every
# other line, comments and spacing included, as it was.
fstab_for_snapshots() {
    awk -v uuid="$1" -v dev="$2" -v line="$3" '
        function ours(   src, n, o, i, named) {
            src = $1
            if (toupper(src) ~ /^UUID=/) src = "UUID=" tolower(substr(src, 6))
            n = split($4, o, ",")
            named = 0
            for (i = 1; i <= n; i++) if (o[i] == "subvol=/@snapshots" || o[i] == "subvol=@snapshots") named = 1
            return $3 == "btrfs" && named && (src == "UUID=" tolower(uuid) || src == dev)
        }
        $1 ~ /^#/ || NF == 0 { print; next }
        $2 == "/.snapshots" && !ours() { print "# simurvan: replaced, not @snapshots: " $0; next }
        $2 == "/.snapshots" { have = 1 }
        $3 == "btrfs" { gsub(/,subvolid=[0-9]+/, ""); gsub(/subvolid=[0-9]+,/, "") }
        { print }
        END { if (!have) print line }'
}

# fstab_check_snapshots UUID DEV OLD NEW: whether NEW is OLD with only the
# snapper step's changes: exactly one line mounts /.snapshots, and it is
# @snapshots of the root file system; every other line is still there,
# each line has the four fields mount needs, and nothing else was added.
fstab_check_snapshots() {
    local uuid=$1 dev=$2 old=$3 new=$4
    awk -v uuid="$uuid" -v dev="$dev" '
        $1 ~ /^#/ || NF == 0 { next }
        NF < 4 { bad = 1 }
        $2 == "/.snapshots" {
            snaps++
            src = $1
            if (toupper(src) ~ /^UUID=/) src = "UUID=" tolower(substr(src, 6))
            if ($3 != "btrfs" || $4 !~ /(^|,)subvol=\/?@snapshots(,|$)/ || (src != "UUID=" tolower(uuid) && src != dev)) bad = 1
        }
        END { exit !(snaps == 1 && !bad) }' <<<"$new" || return 1
    local o n
    o=$(grep -c '' <<<"$old") || true
    n=$(grep -c '' <<<"$new") || true
    [[ -z $old ]] && o=0
    ((n == o || n == o + 1))
}

# replace_fstab OLD NEW: /etc/fstab becomes NEW (put_fstab); the one
# before is kept as /etc/fstab.simurvan-bak. Nothing is written when NEW is
# OLD.
replace_fstab() {
    [[ $1 == "$2" ]] && return 0
    if ((DRY_RUN)); then
        local l
        while IFS= read -r l; do
            log_dim "\$ write /etc/fstab: $l"
        done < <(awk 'NR == FNR { had[$0] = 1; next } !($0 in had)' <(printf '%s\n' "$1") <(printf '%s\n' "$2"))
        return 0
    fi
    if [[ -e $SIMURVAN_ROOT/etc/fstab ]]; then
        sudo cp -p -- /etc/fstab /etc/fstab.simurvan-bak || return 1
    fi
    put_fstab "$2"
}

# put_fstab TEXT: /etc/fstab becomes TEXT in one rename: written beside it
# (same file system) with its owner and mode, synced, and renamed over it.
# A failure before the rename removes the new file and leaves /etc/fstab
# as it was.
put_fstab() {
    local new=/etc/.fstab.simurvan-new
    if ((DRY_RUN)); then
        log_dim "\$ put /etc/fstab back"
        return 0
    fi
    if [[ -e $SIMURVAN_ROOT/etc/fstab ]]; then
        sudo cp -p -- /etc/fstab "$new" || { sudo rm -f -- "$new"; return 1; }
    fi
    if ! printf '%s\n' "$1" | sudo tee -- "$new" >/dev/null ||
        ! sudo sync -- "$new" ||
        ! sudo mv -f -T -- "$new" /etc/fstab; then
        sudo rm -f -- "$new" || true
        return 1
    fi
    sudo sync -- /etc || true
}

# simurvan itself, as its package: the binary, the pacman hook that keeps a
# copy of /boot in every snapshot, the snapper filter that keeps undochange
# away from the update journal, and the boot service that finishes an
# update cut off by a crash (enabled by the package). Built from this
# checkout until the signed simurvan repository serves it.
step_simurvan() {
    if ! pacman -Q simurvan >/dev/null 2>&1; then
        local out
        out=$(scratch_dir)
        run sudo pacman -S --needed --noconfirm base-devel rust git
        run sudo "$INSTALLER_DIR/../packaging/build-packages.sh" "$out"
        if ((DRY_RUN)); then
            log_dim "\$ sudo pacman -U $out/simurvan-*.pkg.tar.zst"
        else
            run sudo pacman -U --noconfirm "$out"/simurvan-*.pkg.tar.*
        fi
        # Built as root: root removes them (audit SH-24).
        run sudo rm -rf -- "$out"
    fi
    run sudo systemctl enable simurvan-update-recover.service
    apply_baseline
    run sudo simurvan boot backup
}

# What every Simurvan machine has besides its packages (ADR 0222), read
# from the same baseline.conf the ISO's installer compiles in and
# `simurvan update` holds installed machines to: the terminal's
# pkgfile-update.timer (ADR 0220), the snapshot timers, the login daemon;
# firmware (ADR 0221): fwupd's settings (share nothing on the local
# network), the LVFS remote off until the person says yes, and nothing that
# asks the network on its own (fwupd-refresh.timer until that yes, and
# passim, its peer cache) masked. A unit that cannot be enabled (another
# login manager holds its alias) is said and left; `simurvan state` names
# it too. A file Simurvan already placed once and the person since edited
# is kept.
# (A step runs in a bash of its own, which gets functions, not these
# paths as variables: each is spelled where it is read.)

# baseline_lines KIND: the rest of each line of KIND, comments dropped.
baseline_lines() {
    awk -v k="$1" '{ sub(/#.*/, "") } $1 == k { $1 = ""; sub(/^ +/, ""); print }' \
        "$INSTALLER_DIR/../system/usr/share/simurvan/baseline.conf"
}

firmware_consent_yes() {
    local f=$SIMURVAN_ROOT/etc/simurvan/firmware-consent
    [[ -r $f ]] && [[ $(grep -v '^[[:space:]]*#' "$f" | grep -v '^[[:space:]]*$' | head -n1 | tr -d '[:space:]') == yes ]]
}

apply_baseline() {
    local unit mode src dst
    while read -r unit; do
        run sudo systemctl enable "$unit" || log_warn "$unit not enabled; simurvan state names it"
    done < <(baseline_lines enable)
    while read -r mode src dst; do
        if [[ -e $SIMURVAN_ROOT$dst ]] && ! cmp -s -- "$SIMURVAN_ROOT$src" "$SIMURVAN_ROOT$dst" &&
            grep -qF -- "\"$dst\"" "$SIMURVAN_ROOT/var/lib/simurvan/baseline.json" 2>/dev/null; then
            log_dim "$dst was edited on this machine; kept"
            continue
        fi
        run sudo install -m "$mode" "$src" "$dst"
    done < <(baseline_lines config)
    local -a masks
    mapfile -t masks < <(
        baseline_lines mask-until-consent | while read -r unit; do
            firmware_consent_yes || printf '%s\n' "$unit"
        done
        baseline_lines mask
    )
    if ((${#masks[@]})); then
        run sudo systemctl mask "${masks[@]}"
    fi
}

# The signed simurvan repository (packaging/repo.conf) in pacman.conf, in
# front of Arch's, so `simurvan update` gets simurvan from it from now on.
# pacman must trust its key first: simurvan-keyring, built here from this
# checkout (only the key file, no Rust build).
step_repo() {
    if ! pacman -Q simurvan-keyring >/dev/null 2>&1; then
        local out
        out=$(scratch_dir)
        # Only the keyring: it is a key file, no Rust build needed.
        run sudo pacman -S --needed --noconfirm base-devel git
        run sudo "$INSTALLER_DIR/../packaging/build-packages.sh" "$out" --only simurvan-keyring
        run sudo pacman -U --noconfirm "$out"/simurvan-keyring-*.pkg.tar.*
        run sudo rm -rf -- "$out"
    fi
    run sudo bash "$INSTALLER_DIR/../packaging/pacman-repo.sh" /etc/pacman.conf
}

# Arch's repositories at Simurvan's dated snapshot (ADR 0012) before any
# package is installed (audit SH-10): simurvan-snapshot names the archive's
# date (built from this checkout until the signed repository serves it);
# pacman-repo.sh, run again now that it is there, points [core], [extra]
# and [multilib] at that date; and every installed package moves to that
# day's version, down or up (-Syy, the downloads through pacman-fetch.sh,
# then -Suu), as packaging/use-snapshot.sh does for CI. Installing from
# today's mirrors first left the machine newer than its own repositories:
# every later `pacman -S` was a partial upgrade, and Simurvan's own builds
# (hyprland, quickshell), older than Arch's of the day, were never
# installed. An install made before this step gets it on its next run.
step_snapshot() {
    if ! pacman -Q simurvan-snapshot >/dev/null 2>&1; then
        local out
        out=$(scratch_dir)
        run sudo pacman -S --needed --noconfirm base-devel git
        run sudo "$INSTALLER_DIR/../packaging/build-packages.sh" "$out" --only simurvan-snapshot
        run sudo pacman -U --noconfirm "$out"/simurvan-snapshot-*.pkg.tar.*
        run sudo rm -rf -- "$out"
    fi
    run sudo bash "$INSTALLER_DIR/../packaging/pacman-repo.sh" /etc/pacman.conf
    run sudo pacman -Syy --noconfirm
    run sudo bash "$INSTALLER_DIR/../packaging/pacman-fetch.sh" -uu
    run sudo pacman -Suu --noconfirm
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

    # The repository and the snapshot come before every package, so each
    # one is installed at the version installed Simurvan systems run
    # (audit SH-10).
    run_step pre-snapshot step_pre_snapshot "snapshot / before changing anything"
    run_step repo step_repo "add the signed simurvan package repository"
    run_step snapshot step_snapshot "move to Simurvan's dated Arch snapshot (pacman -Syyuu)"
    run_step packages step_packages "install base packages"
    run_step snapper-config step_snapper_config "configure snapper for / (@snapshots)"
    run_step simurvan step_simurvan "install simurvan (update with undo, rollback, boot copy)"
    run_step post-snapshot step_post_snapshot "snapshot the freshly installed base"

    log_ok "done. Next: simurvan doctor"
}

# Allow tests to source this file without running main.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
