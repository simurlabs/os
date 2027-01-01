#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && pass || fail` is intended: pass never fails
# End-to-end test on a real simurvan install (x86_64, UEFI, Limine: ADR 0021),
# started at every boot by iso-e2e.service until it finishes. State lives
# in /var/log/e2e (the @log subvolume, untouched by rollback). Prints
# "E2E: PASS|FAIL <name>" lines to the serial console, then
# "E2E-STAGE-DONE <n>" or "E2E-RESULT PASS|FAIL".
#
#   boot 1  the fresh install: the login screen and the desktop, the time
#           from the login to the shell, the desktop used by its keys
#           (windows, floating, workspaces, launcher, file chooser), every
#           panel of the shell at work (panels-guest.sh, ADR 0228); no failed
#           unit, no error in the kernel's or any service's log, the
#           network up by itself; layout, boot, doctor, services, desktop
#           programs; install.sh --dry-run as the user; the signed simurvan
#           repository (keyring, pacman.conf); a real update from the Arch
#           mirrors and that repository; then canary
#           updates: a good one, one that deletes the initramfs (undone);
#           rollback to before the good one
#   boot 2  the rolled-back system; a power cut (sysrq b) while pacman is
#           half way through an update that deleted the initramfs
#   boot 3  must have started from the previous kernel's slot (the normal
#           entry has no initramfs); the recovery service undid the update
#           and made the normal entry the default again
#   boot 4  the normal entry boots again, with the restored initramfs; an
#           update that changes the initramfs leaves a trial boot pending
#   boot 5  that trial: Limine booted the trial entry once, and
#           simurvan-boot-check made the new initramfs the default; then
#           updates refused with nothing changed (EFI partition full,
#           read-only, unmounted; Limine config broken); then an update
#           whose initramfs is zeros (the health check cannot tell)
#   boot 6  its trial: panics and resets by itself (no script runs; the
#           runner only checks that it ended on its own)
#   boot 7  the firmware took the previous kernel's slot by itself;
#           simurvan-boot-check recorded the failed trial; doctor says so;
#           the fix (canary 10 rebuilds the initramfs) keeps that slot as
#           the fallback, and its first boot is a trial
#   boot 8  the trial of the fix: confirmed, the failed trial answered,
#           doctor clean. Setup for a real kernel update: the previous
#           release of Arch's linux package (pacman -U, outside the test)
#   boot 9  running that release; `simurvan update` to the snapshot's own
#           linux package from a repository: a real kernel update; the
#           previous kernel's modules are kept
#   boot 10 the new kernel's trial: confirmed; the previous kernel's slot
#           is asked for once
#   boot 11 the previous kernel's slot: it runs with its own modules
#           (they load, the network comes up)
#   boot 12 the normal entry again, the new kernel; doctor clean. Then a
#           hardware row's settings through the later path
#           (hw-settings-guest.sh: a row with nothing to install written
#           into the record by the test; simurvan-hardware-later applies its
#           module line and service with `simurvan update --state-only`: a
#           first try undone, the next applied, every fact proven); then
#           `simurvan rollback` to before that update
#   boot 13 the rolled-back system is the one before that update
#
# Two chains (ADR 0037), each on its own copy-on-write layer over the same
# installed disk, booted side by side by iso-x86_64.sh; the chain comes as
# the credential simurvan.e2e.chain (an SMBIOS OEM string):
#   canary  boots 1 to 8 above; boot 8 ends with the trial of the fix and
#           doctor clean after that whole history
#   kernel  the fresh install's first boot is boot 8's setup (the previous
#           release of linux), then boots 9 to 13 above
#
# Never run this on a real machine.

set -uo pipefail

STATE=/var/log/e2e
POOL=/root/e2e/pool
REPO=/srv/e2e
mkdir -p "$STATE"
FAILS=0
EFI_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
# A hardware row's settings through the later path (boots 12 and 13).
# shellcheck source=e2e/hw-settings-guest.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/hw-settings-guest.sh"
# Each boot keeps its own journal (journal-lib.sh): synced to the @log disk
# every 5 s while this runs, and recorded with systemd's jobs and failed
# units in $STATE/journal/<chain>-stage<n>.log before the boot ends.
# shellcheck source=e2e/journal-lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/journal-lib.sh"
# Every panel of the desktop shell at work (boot 1, ADR 0228).
# shellcheck source=e2e/panels-guest.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/panels-guest.sh"
e2e_journal_keep 5
# ADR 0041: what the installed system carries of each hop of the boot
# screen's frame handed on, and when the desktop is on the screen.
# shellcheck source=e2e/handoff-lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/handoff-lib.sh"
# The NVIDIA paths as this system would take them (R1, ADR 0043):
# nonfree-lib.sh, after the real update.
# shellcheck source=e2e/nonfree-lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/nonfree-lib.sh"
# Test-only: the simurvan channels come from the copy the runner froze
# when the job started (repo-frozen-lib.sh; iso-live.sh set the servers
# before the first boot and kept the installer's pacman.conf as
# /root/e2e/pacman.conf.installed).
# shellcheck source=e2e/repo-frozen-lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/repo-frozen-lib.sh"
INSTALLED_CONF=/root/e2e/pacman.conf.installed

# Also on the VM's screen (tty1), where the runner takes screenshots;
# never while boot 1's handoff is watched (E2E_TTY1=0, below): text this
# test wrote on the console would be a console frame of the test's own.
E2E_TTY1=1
say() {
    printf 'E2E: %s\n' "$*"
    printf '%s\n' "$*" >>"$STATE/log"
    if ((E2E_TTY1)); then printf 'E2E: %s\n' "$*" >/dev/tty1 2>/dev/null || true; fi
}
pass() { say "PASS $1"; }
fail() { say "FAIL $1: $(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-4000)"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
out_of() { "$@" 2>&1; echo "exit=$?"; }
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
canary() { pacman -Q e2e-canary 2>/dev/null | awk '{print $2}'; }
# A Boot Loader Interface EFI variable as text (4 attribute bytes, then UTF-16LE).
efivar() { [[ -f /sys/firmware/efi/efivars/$1-$EFI_GUID ]] && tail -c +5 "/sys/firmware/efi/efivars/$1-$EFI_GUID" | iconv -f UTF-16LE -t UTF-8 | tr -d '\0'; }
efivar_list() { # a list variable (LoaderEntries): one identifier per line
    [[ -f /sys/firmware/efi/efivars/$1-$EFI_GUID ]] && tail -c +5 "/sys/firmware/efi/efivars/$1-$EFI_GUID" | iconv -f UTF-16LE -t UTF-8 | tr '\0' '\n'
}
# Simurvan's entries as the boot variables name them (ADR 0178): the menu's
# identifiers (Limine's, from `Advanced options/<title>`), or the flat ones
# of a config a rollback wrote, until the boot check gives it the menu
# again. A variable for the next boot must name an entry the config has,
# in the config's own layout (entry_in_config): Limine finds no other.
is_normal() { [[ $1 == Simurvan || $1 == simurvan ]]; }
is_slot() { [[ $1 == Advanced-options.Previous-kernel--[AB]- || $1 == simurvan-previous-[ab] ]]; }
is_trial() { [[ $1 == Advanced-options.New-kernel--trial- || $1 == simurvan-trial ]]; }
entry_in_config() { # entry_in_config ID: limine.conf has the entry ID names
    local line
    case $1 in
        Simurvan) line='/Simurvan' ;;
        Advanced-options.Previous-kernel--A-) line='//Previous kernel (A)' ;;
        Advanced-options.Previous-kernel--B-) line='//Previous kernel (B)' ;;
        Advanced-options.New-kernel--trial-) line='//New kernel (trial)' ;;
        simurvan | simurvan-previous-[ab] | simurvan-trial) line=/$1 ;;
        *) return 1 ;;
    esac
    grep -qxF -- "$line" /boot/limine/limine.conf
}
next_slot() { is_slot "$1" && entry_in_config "$1"; }
next_trial() { is_trial "$1" && entry_in_config "$1"; }
slot_id() { # slot_id a|b: the identifier of that slot's entry in limine.conf's layout
    if grep -qx '/Advanced options' /boot/limine/limine.conf; then
        echo "Advanced-options.Previous-kernel--${1^^}-"
    else
        echo "simurvan-previous-$1"
    fi
}
FALLBACK_TITLE='^(//All drivers \(fallback\)|/simurvan-fallback-initramfs)$'

simurvan_slots_ok() { # both slots complete: every manifest line's file, size and content
    local slot name size
    for slot in /boot/simurvan/slot-a /boot/simurvan/slot-b; do
        [[ -s $slot/manifest ]] || return 1
        while read -r name size _; do
            [[ $(stat -c %s "$slot/$name" 2>/dev/null) == "$size" ]] || return 1
            cmp -s "$slot/$name" "/boot/$name" || return 1
        done <"$slot/manifest"
    done
}

esp_state() { # what is on the EFI partition, for the log
    {
        echo "--- ESP ($1)"
        ls -la /boot /boot/limine /boot/simurvan /boot/simurvan/slot-a /boot/simurvan/slot-b 2>&1
        cat /boot/limine/limine.conf 2>&1
        for v in LoaderEntryDefault LoaderEntryOneShot LoaderEntrySelected LoaderImageIdentifier LoaderInfo; do echo "$v=$(efivar "$v")"; done
        echo "LoaderEntries=$(efivar_list LoaderEntries | tr '\n' ' ')"
        efibootmgr 2>&1 | head -n 20
    } >>"$STATE/log"
}

publish() { # the [e2e] repository offers exactly this canary version
    # pacman skips a database no newer than its copy (second resolution):
    # two publishes in one second would look like no change.
    sleep 2
    rm -f "$REPO"/*
    cp "$POOL/e2e-canary-$1-1-any.pkg.tar.gz" "$REPO/"
    repo-add -q "$REPO/e2e.db.tar.gz" "$REPO"/e2e-canary-*.pkg.tar.gz
}
e2e_repo_only() { # pacman sees only the test repository
    [[ -f /etc/pacman.conf.real ]] || cp /etc/pacman.conf /etc/pacman.conf.real
    cat >/etc/pacman.conf <<'CONF'
[options]
Architecture = auto
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional

[e2e]
SigLevel = Optional TrustAll
Server = file:///srv/e2e
CONF
    mkdir -p "$REPO"
}
real_repos() { [[ -f /etc/pacman.conf.real ]] && cp /etc/pacman.conf.real /etc/pacman.conf; }

# Everything installer/install.sh could change, as one hash: packages,
# fstab, snapshots, and the user's installer state.
# ADR 0029: the state of a machine installed before the facts existed:
# no fbcon=nodefer or initramfs_async=0 on any entry, fstrim.timer not
# enabled.
state_old() {
    sed -i -E '/^    cmdline: /s/ (fbcon=nodefer|initramfs_async=0)//g' /boot/limine/limine.conf
    systemctl disable --quiet fstrim.timer
    # ADR 0035: mkinitcpio's own preset, no fallback image, and no Limine
    # entry for it (the entry runs from its title to the next blank line).
    sed 's/%PKGBASE%/linux/g' /usr/share/mkinitcpio/hook.preset >/etc/mkinitcpio.d/linux.preset
    sed -i -E '/^(\/\/All drivers \(fallback\)|\/simurvan-fallback-initramfs)$/,/^$/d' /boot/limine/limine.conf
    rm -f /boot/initramfs-linux-fallback.img
    sync
}
cmdlines_have() { # every entry's command line has $1
    ! grep '^    cmdline: ' /boot/limine/limine.conf | grep -qvw -- "$1"
}

install_state() {
    {
        pacman -Q
        sha256sum /etc/fstab
        ls -1 /.snapshots
        ls -la /home/saman/.local/state/simurvan 2>&1
    } 2>&1 | sha256sum | awk '{print $1}'
}

# Phase 0: the first real run of `install.sh --dry-run`, as the normal user,
# on a real Arch install (UEFI, btrfs root on @). Every preflight check must
# pass, every step must be listed, and nothing may change.
installer_dry_run() {
    local d o before after steps
    d=$(mktemp -d /tmp/simurvan-installer.XXXXXX)
    cp -r /root/e2e/installer /root/e2e/system "$d/" && chown -R saman: "$d" || { fail "installer dry run" "cannot copy the installer"; return; }
    before=$(install_state)
    o=$(out_of runuser -u saman -- env HOME=/home/saman NO_COLOR=1 bash "$d/installer/install.sh" --dry-run)
    after=$(install_state)
    printf '%s\n' "$o" >>"$STATE/log"
    # Seven steps since audit SH-10 added `snapshot` (was 6).
    steps=$(grep -c '^==> would run: ' <<<"$o")
    if grep -q 'exit=0' <<<"$o" && grep -q 'all preflight checks passed' <<<"$o" &&
        ! grep -q '^FAIL' <<<"$o" && ((steps == 7)); then
        pass "install.sh --dry-run as saman: every preflight check passed, $steps steps listed"
    else
        fail "install.sh --dry-run" "$o"
    fi
    [[ $before == "$after" ]] && pass "install.sh --dry-run changed nothing (packages, fstab, snapshots, state)" ||
        fail "install.sh --dry-run changed the system"
    rm -rf -- "$d"
}

# Phase 1: the installed system gets simurvan from the signed repository
# (packaging/repo.conf), and pacman trusts only the key that signs it.
repo_installed() {
    local REPO_NAME REPO_GITHUB REPO_URL REPO_CHANNEL REPO_KEY_FPR first conf
    # shellcheck source=../packaging/repo.conf
    source /root/e2e/repo.conf || { fail "repo.conf" "missing from the test files"; return; }
    pacman -Qkk simurvan-keyring >/dev/null 2>&1 &&
        pass "simurvan-keyring is installed as its package, every file intact" || fail "simurvan-keyring" "$(pacman -Qkk simurvan-keyring 2>&1 | tail -n3)"
    gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys "$REPO_KEY_FPR" 2>/dev/null |
        awk -F: '$1 == "pub" { ok = ($2 == "f" || $2 == "u") } END { exit !ok }' &&
        pass "pacman trusts the repository key $REPO_KEY_FPR" || fail "repository key not trusted"
    first=$(awk '/^[[:space:]]*\[[^]]+\][[:space:]]*$/ && !/^[[:space:]]*\[options\]/ { gsub(/[][[:space:]]/, ""); print; exit }' /etc/pacman.conf)
    [[ $first == "$REPO_NAME" ]] && pass "[$REPO_NAME] is the first repository in pacman.conf" || fail "repository order" "first is [$first]"
    # ADR 0043: [simurvan-nonfree] only on a machine with one of its
    # packages; this VM (virtio GPU) has none.
    ! grep -qE '^[[:space:]]*\[simurvan-nonfree\]' /etc/pacman.conf && ! pacman -Qq nvidia-580xx >/dev/null 2>&1 && ! pacman -Qq nvidia-580xx-utils >/dev/null 2>&1 &&
        pass "no [simurvan-nonfree] in pacman.conf, and none of its packages, on a machine that needs none" ||
        fail "[simurvan-nonfree] on a machine without NVIDIA" "$(grep -n nonfree /etc/pacman.conf 2>&1)"
    # ADR 0012: Arch's repositories read the dated snapshot the
    # simurvan-snapshot package names, and the installed system is exactly
    # that snapshot (nothing in it is newer than what is installed).
    local date servers
    date=$(pacman -Q simurvan-snapshot 2>/dev/null | awk '{ print $2 }' | sed -E 's/-[0-9]+$//; s|\.|/|g')
    servers=$(pacman-conf --repo core 2>&1; pacman-conf --repo extra 2>&1)
    [[ $date =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] &&
        ! grep '^Server' <<<"$servers" | grep -vq "/$date/" && grep -q '^Server = https://archive.archlinux.org/repos/' <<<"$servers" &&
        pass "Arch's repositories read the snapshot of $date" || fail "snapshot servers" "$date; $(tr '\n' ';' <<<"$servers")"
    if pacman -Sy >/dev/null 2>&1; then
        local newer
        newer=$(pacman -Qu 2>/dev/null | grep -v '^simurvan' || true)
        [[ -z $newer ]] && pass "the installed system is exactly the snapshot (nothing newer in it)" ||
            fail "installed system differs from the snapshot" "$newer"
    else
        fail "pacman -Sy against the snapshot" "$(pacman -Sy 2>&1 | tail -n3)"
    fi
    # pacman-conf spells the levels out (PackageRequired, DatabaseRequired).
    # The pacman.conf the installer wrote, as every real install has it.
    conf=$(pacman-conf --config "$INSTALLED_CONF" --repo "$REPO_NAME" 2>&1)
    grep -qxF "Server = $REPO_URL/$REPO_CHANNEL" <<<"$conf" &&
        grep -qE '^SigLevel = (.* )?(Package)?Required( |$)' <<<"$conf" &&
        grep -qE '^SigLevel = (.* )?DatabaseRequired( |$)' <<<"$conf" &&
        pass "[$REPO_NAME] serves $REPO_CHANNEL, signatures required" || fail "repository section" "$(tr '\n' ';' <<<"$conf")"
    repo_frozen_only "$REPO_NAME" "$REPO_CHANNEL" &&
        pass "test-only: pacman reads [$REPO_NAME] from the run's frozen copy ($E2E_REPO_FROZEN/$REPO_CHANNEL) alone, every other line of the installer's pacman.conf as it was" ||
        fail "frozen copy" "$(diff "$INSTALLED_CONF" /etc/pacman.conf 2>&1 | tr '\n' ';')"
}
# repo_frozen_only NAME CHANNEL: /etc/pacman.conf is the installer's but
# for the Server lines, and [NAME]'s only server is the frozen CHANNEL,
# with the installer's signature levels.
repo_frozen_only() { e2e_repo_frozen_only /etc/pacman.conf "$INSTALLED_CONF" "$1" "$2"; }
# After a real update: pacman synced the signed database from the
# published repository (a database that fails its signature is an error).
repo_synced() {
    local REPO_NAME REPO_GITHUB REPO_URL REPO_CHANNEL REPO_KEY_FPR n
    # shellcheck source=../packaging/repo.conf
    source /root/e2e/repo.conf || return
    n=$(pacman -Slq "$REPO_NAME" 2>/dev/null | grep -cxE 'simurvan|simurvan-keyring|simurvan-snapshot')
    ((n == 3)) && pass "the signed [$REPO_NAME] database synced: simurvan, simurvan-keyring and simurvan-snapshot offered" ||
        fail "repository sync" "$(pacman -Sl "$REPO_NAME" 2>&1 | head -n5)"
    # Nothing the update ran wrote the live servers back.
    repo_frozen_only "$REPO_NAME" "$REPO_CHANNEL" &&
        pass "test-only: after the update pacman still reads [$REPO_NAME] from the frozen copy alone" ||
        fail "frozen copy after the update" "$(diff "$INSTALLED_CONF" /etc/pacman.conf 2>&1 | tr '\n' ';')"
}
# The section nonfree_paths builds (pacman-repo.sh --print-nonfree, the
# live server) reads the frozen copy too.
repo_frozen_conf() { e2e_repo_frozen "$1" /root/e2e/repo.conf; }

finish() {
    real_repos
    if ((FAILS == 0)) && [[ ! -s $STATE/failed ]]; then
        say "E2E-RESULT PASS"
    else
        say "E2E-RESULT FAIL ($(sort -u "$STATE/failed" | tr '\n' ' '))"
    fi
    echo finished >"$STATE/finished"
    e2e_boot_record "$STATE/journal" "${JOURNAL_NAME:-unknown}"
    sync
    systemctl poweroff
}
next_boot() { # end this boot's stage; the runner boots the next one
    echo "$1" >"$STATE/stage"
    e2e_boot_record "$STATE/journal" "${JOURNAL_NAME:-unknown}"
    sync
    say "E2E-STAGE-DONE $(($1 - 1))"
    systemctl poweroff
    exit 0
}

# The runner takes the screen the guest names (qmp_shots.py, E2E-SHOT) and
# says so on its web server; the screen changes only after that.
shot() { # shot NAME
    say "E2E-SHOT $1"
    local _
    for _ in $(seq 1 60); do
        curl -fsS -m 2 -o /dev/null "http://10.0.2.2:8000/shots/$1" 2>/dev/null && return 0
        sleep 0.5
    done
    fail "screen $1" "the runner did not take it within 30 s"
}
# saman's desktop session as the shell and the keys see it: his runtime
# directory, the newest Hyprland instance, its Wayland socket (quickshell
# finds its instance by WAYLAND_DISPLAY: without it `qs ipc` says "no
# running instances ... on the current display") and the session bus.
# saman_env finds them into SAMAN_ENV and is false, naming in
# SAMAN_ENV_MISSING what is not there, when one is missing.
SAMAN_ENV=() SAMAN_ENV_MISSING='' SAMAN_ENV_SOCKS=()
saman_env() {
    local run sig wl
    local -a miss=()
    run=/run/user/$(id -u saman 2>/dev/null)
    sig=$(find "$run/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2)
    wl=$(find "$run" -mindepth 1 -maxdepth 1 -type s -name 'wayland-*' -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2)
    [[ -d $run ]] || miss+=("XDG_RUNTIME_DIR ($run)")
    [[ -n $sig && -S $run/hypr/$sig/.socket.sock ]] || miss+=("HYPRLAND_INSTANCE_SIGNATURE (no Hyprland in $run/hypr)")
    [[ -n $wl ]] || miss+=("WAYLAND_DISPLAY (no wayland-* socket in $run)")
    [[ -S $run/bus ]] || miss+=("DBUS_SESSION_BUS_ADDRESS (no $run/bus)")
    SAMAN_ENV=(XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" WAYLAND_DISPLAY="$wl"
        DBUS_SESSION_BUS_ADDRESS="unix:path=$run/bus" HOME=/home/saman)
    SAMAN_ENV_MISSING=$(IFS=';'; printf '%s' "${miss[*]}")
    if ((${#miss[@]} == 0)); then
        SAMAN_ENV_SOCKS=("$run/$wl" "$run/hypr/$sig/.socket.sock")
        return 0
    fi
    SAMAN_ENV_SOCKS=()
    return 1
}
# As saman, in his desktop session: the env found once holds while its
# sockets are there; before the login, or once Hyprland is gone, it is
# found again on each call.
as_saman() {
    if ! { ((${#SAMAN_ENV_SOCKS[@]} == 2)) && [[ -S ${SAMAN_ENV_SOCKS[0]} && -S ${SAMAN_ENV_SOCKS[1]} ]]; }; then
        saman_env || :
    fi
    runuser -u saman -- env "${SAMAN_ENV[@]}" "$@"
}
window() { # window CLASS: its first mapped, shown window in hyprctl -j clients (JSON)
    as_saman hyprctl -j clients 2>/dev/null |
        jq -c --arg c "$1" 'first(.[] | select(.class == $c and .mapped and (.hidden | not))) // empty' 2>/dev/null
}
wait_until() { # wait_until SECONDS CMD...: true once CMD is
    local end=$((SECONDS + $1))
    shift
    while ((SECONDS < end)); do
        "$@" && return 0
        sleep 0.5
    done
    "$@"
}

# ADR 0080: the theme is applied again at the login, before the desktop
# starts, only to the generated files whose text changed. Before the login,
# saman's home is made as an install from before ADR 0080 with one stale
# file would be: no record, and foot's theme file another theme's (the
# terminal is not on the screen at the login). At the login: that file is
# the configured theme's again, its old copy kept as .bak, the nineteen
# files on record (a key is a lowercase name, `hyprlock-theme` with a hyphen
# since ADR 0137, `gtk4` and `gtk3` with a digit since ADR 0237), and the
# shell's theme.json, already right, not written (its time kept).
THEME_C=/home/saman/.config
THEME_RECORD=/home/saman/.local/state/simurvan/theme-applied
theme_login_prepare() {
    rm -f -- "$THEME_RECORD"
    runuser -u saman -- simurvan theme render foot --theme lapis --output "$THEME_C/foot/simurvan-theme.ini" >>"$STATE/log" 2>&1
    stat -c %y -- "$THEME_C/simurvan/theme.json" >"$STATE/theme-json-time" 2>&1
}
theme_login_check() {
    local want got
    want=$(runuser -u saman -- env HOME=/home/saman simurvan theme render foot 2>&1)
    got=$(cat -- "$THEME_C/foot/simurvan-theme.ini" 2>&1)
    [[ $got == "$want" ]] && grep -qF -- '--theme lapis' "$THEME_C/foot/simurvan-theme.ini.bak" 2>/dev/null &&
        [[ $(grep -c $'^[a-z][a-z0-9-]*\t[0-9a-f]\{64\}$' "$THEME_RECORD" 2>/dev/null) == 19 ]] &&
        [[ $(stat -c %y -- "$THEME_C/simurvan/theme.json" 2>&1) == "$(cat "$STATE/theme-json-time")" ]] &&
        journalctl -b -q --no-pager -o cat -t simurvan-theme 2>/dev/null | grep -qF 'foot/simurvan-theme.ini.bak' &&
        pass "ADR 0080: the login applied the theme again: a stale foot theme file is the configured theme's, its copy kept as .bak, theme.json untouched, nineteen files on record (Neovim's since ADR 0235, the apps' since ADR 0237)" ||
        fail "ADR 0080 theme at login" "$(head -n 2 "$THEME_C/foot/simurvan-theme.ini" 2>&1); bak: $(head -n 1 "$THEME_C/foot/simurvan-theme.ini.bak" 2>&1); record: $(cat "$THEME_RECORD" 2>&1); theme.json $(stat -c %y -- "$THEME_C/simurvan/theme.json" 2>&1) was $(cat "$STATE/theme-json-time" 2>&1); journal: $(journalctl -b -q --no-pager -o cat -t simurvan-theme 2>&1 | tail -n 8)"
}

# ADR 0014: the machine boots quietly to Simurvan's own login screen, and
# the password set at install time logs in to the desktop. The host types
# it (qmp_shots.py) once this says E2E-GREETER-READY.
login_screen() {
    local i
    # ADR 0180: nothing of udev's or systemd's on the screen, and with no
    # root to open no boot screen at all (plymouth.enable=0, no splash).
    grep -qx 'timeout: 0' /boot/limine/limine.conf &&
        grep -q '^    cmdline: .* quiet loglevel=3 udev.log_level=3 systemd.show_status=false .*plymouth.enable=0\b' /boot/limine/limine.conf &&
        ! grep -q '^    cmdline: .*[[:space:]]splash\b' /boot/limine/limine.conf &&
        pass "boot menu hidden (timeout 0), quiet boot, no boot screen (plymouth.enable=0)" || fail "quiet boot" "$(cat /boot/limine/limine.conf)"
    grep -qw 'fbcon=nodefer' /proc/cmdline && grep -qw 'initramfs_async=0' /proc/cmdline &&
        pass "the installed kernel binds its console early (fbcon=nodefer) and unpacks the initramfs before init (initramfs_async=0)" ||
        fail "the installed kernel's command line lacks fbcon=nodefer or initramfs_async=0" "$(cat /proc/cmdline)"
    # ADR 0040: the console's colour 0 is the boot screen's night,
    # Zafaran night rgb(26, 29, 36) (ADR 0070), from the command line; the
    # kernel took it.
    [[ $(cut -d, -f1 /sys/module/vt/parameters/default_red),$(cut -d, -f1 /sys/module/vt/parameters/default_grn),$(cut -d, -f1 /sys/module/vt/parameters/default_blu) == 26,29,36 ]] &&
        pass "the console's black is the boot screen's night (vt.default_red/grn/blu: 26,29,36)" ||
        fail "console colour 0" "$(cat /proc/cmdline); $(cat /sys/module/vt/parameters/default_red /sys/module/vt/parameters/default_grn /sys/module/vt/parameters/default_blu 2>&1)"
    # ADR 0023, 0176: Simurvan's look in Limine (Zafaran night, no name),
    # its wallpaper on the EFI partition, and the config written again
    # unchanged (no other system).
    grep -qx 'backdrop: 1A1D24' /boot/limine/limine.conf &&
        grep -qx 'interface_branding:' /boot/limine/limine.conf &&
        cmp -s /boot/limine/simurvan.png /usr/share/simurvan/boot/limine.png &&
        pass "Limine carries Simurvan's look and wallpaper" || fail "Limine look" "$(head -n 20 /boot/limine/limine.conf; ls -la /boot/limine)"
    # ADR 0180 (amends ADR 0023 decision 5): no root to open, so no boot
    # screen: no Plymouth in the initramfs, plymouth.enable=0 and no splash
    # on this boot's command line, no plymouthd running; the theme stays
    # set for a root encrypted later, shown only when it asks.
    # Decision 6: the person's name.
    ! lsinitcpio /boot/initramfs-linux.img | grep -q 'plymouth' &&
        grep -qw 'plymouth.enable=0' /proc/cmdline && ! grep -qw splash /proc/cmdline && ! pgrep -x plymouthd >/dev/null &&
        grep -qx 'Theme=simurvan' /etc/plymouth/plymouthd.conf && grep -qx 'ShowDelay=30' /etc/plymouth/plymouthd.conf &&
        pass "no boot screen: no Plymouth in the initramfs or running, plymouth.enable=0 (ADR 0180)" ||
        fail "no boot screen" "$(lsinitcpio /boot/initramfs-linux.img | grep -c plymouth) $(cat /proc/cmdline); plymouthd: $(pgrep -a plymouthd); $(cat /etc/plymouth/plymouthd.conf)"
    [[ $(getent passwd saman | cut -d: -f5) == "Saman Shirdel" ]] &&
        pass "the user carries the person's name" || fail "full name" "$(getent passwd saman)"
    out=$(simurvan boot config 2>&1) && grep -q 'Unchanged: Limine.s menu: Simurvan only' <<<"$out" &&
        pass "simurvan boot config: Simurvan only, unchanged" || fail "simurvan boot config" "$out"
    fc-list ':family=Libron H' family | grep -q 'Libron H' &&
        pass "Libron is installed" || fail "Libron font" "$(fc-list | grep -i libron)"
    systemctl is-enabled --quiet greetd.service && [[ -f /usr/lib/systemd/system/greetd.service.d/simurvan.conf ]] &&
        pass "greetd enabled with Simurvan's configuration" || fail "greetd" "$(systemctl status greetd 2>&1 | head -n5)"
    for i in $(seq 1 90); do
        pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null && break
        sleep 1
    done
    if pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null; then
        pass "Simurvan's login screen is up ($((i))s after the guest test started)"
    else
        fail "login screen" "$(journalctl -b -u greetd --no-pager 2>&1 | tail -n 15; journalctl -b --no-pager -t simurvan-greeter -t simurvan-greeter-hyprland -t simurvan-greeter-qs 2>&1 | tail -n 25)"
        return
    fi
    # The keyboard chosen at install (German, iso-live.sh) on the console
    # and for the login screen and the desktop; the password below is typed
    # as on a German keyboard, so it only logs in when the login screen reads
    # German too. Installed in UTC, not Tehran's time zone: German alone,
    # no Persian and no Alt+Shift switch (ADR 0078).
    grep -qx 'KEYMAP=de' /etc/vconsole.conf && grep -q 'kb_layout = "de",' /etc/simurvan/keyboard.lua &&
        grep -q 'kb_options = "",' /etc/simurvan/keyboard.lua &&
        pass "the keyboard chosen at install: console de, login screen and desktop de (no Persian outside Tehran)" ||
        fail "keyboard" "$(cat /etc/vconsole.conf /etc/simurvan/keyboard.lua 2>&1)"
    # ADR 0040: when the boot screen let go and the login screen came, on
    # the guest's clock (the host's handoff.tsv has the screens).
    say "NOTE handoff: $(journalctl -b -o short-monotonic --no-pager -q -u plymouth-quit -u greetd -t simurvan-greeter 2>&1 | head -n 12 | tr '\n' ';')"
    # ADR 0041: which hops of the frame handed on this system carries; the
    # runner arms the strict judge of the screen only when every one is.
    say "E2E-HANDOFF-HOPS $(e2e_handoff_hops /)"
    theme_login_prepare
    sleep 3   # the field takes focus, the Simurgh and its field have faded in
    # What reached the screen, judged by its pixels on the host
    # (check_greeter.py): a greeter that runs and shows nothing passes
    # every check above (ADR 0036).
    shot greeter
    say "E2E-GREETER-READY"
    # From the login to the shell on the screen: the moment logind opened
    # saman's session (greetd opens it once the password is accepted) to
    # the first time saman's Hyprland lists both of the shell's layers
    # (layers_at), asked every 0.2 s. Logged for the run's speed summary
    # (E2E-TIME login-to-shell-layers). Then on to the desktop complete
    # (shown): ADR 0074's cover gone, by its own word, not merely unlisted
    # (e2e_desktop_complete: before its first frame it is not listed
    # either, while the island and the rail already are).
    local shown='' layers_at='' opened ms lay
    for i in $(seq 1 600); do
        if pgrep -u saman -x Hyprland >/dev/null; then
            lay=$(as_saman hyprctl layers 2>/dev/null)
            [[ -z $layers_at ]] && e2e_shell_layers_listed "$lay" && layers_at=$(date +%s.%N)
            if e2e_desktop_complete "$lay" "/run/user/$(id -u saman)"; then
                shown=$(date +%s.%N)
                break
            fi
        fi
        sleep 0.2
    done
    # ADR 0041: the desktop is on the screen; the runner's watch of the
    # handoff ends a moment after this. The console is the test's again.
    if [[ -n $shown ]]; then
        say "E2E-DESKTOP-SHOWN"
    fi
    E2E_TTY1=1
    # ADR 0074: Return to the desktop's first complete frame, as the
    # desktop's cover measured it; the runner gates on it.
    local speed
    speed=$(e2e_handoff_speed)
    if [[ $speed =~ enter-to-desktop=([0-9]+) ]]; then
        say "E2E-TIME enter-to-desktop ${BASH_REMATCH[1]}"
        say "NOTE handoff speed: $speed"
    else
        fail "login speed line" "no SIMURVAN-HANDOFF line in the journal: $(journalctl -b -q --no-pager -t simurvan-handoff -t simurvan-session 2>&1 | tail -n 8)"
    fi
    if pgrep -u saman -x Hyprland >/dev/null && pgrep -u saman -f '/usr/share/simurvan/shell' >/dev/null; then
        pass "the password from the install logs in: saman's desktop and shell are running"
        theme_login_check
    else
        fail "login" "$(journalctl -b -u greetd --no-pager 2>&1 | tail -n 15; pgrep -a -f 'Hyprland|quickshell|agreety')"
    fi
    # logind's "session started" entry (its message id), saman's by its
    # USER_ID field, class user (not the manager session of his user
    # manager): no dependence on the wording, which systemd changed.
    opened=$(journalctl -b -q --no-pager -o short-unix MESSAGE_ID=8d45620c1a4348dbb17410da57c60c66 USER_ID=saman CLASS=user 2>/dev/null | head -n1 | cut -d' ' -f1)
    [[ -n $opened ]] || opened=$(journalctl -b -q --no-pager -o short-unix MESSAGE_ID=8d45620c1a4348dbb17410da57c60c66 USER_ID=saman 2>/dev/null | head -n1 | cut -d' ' -f1)
    ms=''
    [[ -n $layers_at && $opened =~ ^[0-9]+\.[0-9]+$ ]] && ms=$(awk -v a="$opened" -v b="$layers_at" 'BEGIN { printf "%d", (b - a) * 1000 }')
    if [[ $ms =~ ^[0-9]+$ ]] && ((ms < 120000)); then
        say "E2E-TIME login-to-shell-layers $ms"
        pass "the shell's layers were up ${ms} ms after the login (logind's session of saman to island and rail in hyprctl layers)"
    else
        fail "login to shell time" "session opened at '${opened:-never}', layers seen at '${layers_at:-never}'; $(journalctl -b -q --no-pager -u systemd-logind 2>&1 | tail -n 8)"
    fi
    # What happened between the two, with times, for whoever reads a slow
    # or failed run: every journal entry of the window (both the system's
    # and saman's units, D-Bus activations included) and the start of
    # saman's user manager.
    if [[ $opened =~ ^[0-9]+\.[0-9]+$ ]]; then
        local until=$((${opened%.*} + 120))
        [[ $shown =~ ^[0-9]+\.[0-9]+$ ]] && until=$((${shown%.*} + 2))
        {
            echo "--- from the login to the shell's layers: the journal (session opened at ${opened}, layers seen at ${layers_at:-never}, desktop complete at ${shown:-never})"
            journalctl -b -q --no-pager -o short-precise --since "@${opened%.*}" --until "@$until" 2>&1 |
                grep -vE 'simurvan-session\[[0-9]+\]: +[a-zA-Z ]*$' | head -n 600
            echo "--- saman's user units by start time (systemd-analyze --user blame)"
            as_saman systemd-analyze --user blame 2>&1 | head -n 30
        } >>"$STATE/log"
    fi
    # Running is not enough: the desktop must own the screen. Ask saman's
    # Hyprland for its monitors and take a picture of what it shows.
    local uid run sig mons
    uid=$(id -u saman)
    run=/run/user/$uid
    sleep 10   # the shell draws
    sig=$(find "$run/hypr" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | head -n1)
    mons=$(runuser -u saman -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl monitors 2>&1)
    if grep -q '^Monitor ' <<<"$mons" && grep -q 'dpmsStatus: 1' <<<"$mons" && ! grep -q 'disabled: true' <<<"$mons"; then
        pass "the desktop owns the screen: $(grep -m1 '^Monitor ' <<<"$mons" | cut -d' ' -f2) $(grep -m1 -oE '[0-9]+x[0-9]+@' <<<"$mons" | tr -d @)"
    else
        fail "desktop on screen" "$mons; $(tail -n 30 "$run/hypr/$sig/hyprland.log" 2>&1); $(journalctl -b -t simurvan-session --no-pager 2>&1 | tail -n 20)"
    fi
    # ADR 0409: the shell's resident memory once the desktop is complete
    # and has drawn its 10 s, for the run's speed summary and its budget
    # (E2E-TIME shell-idle-rss-mb). The shell's process as the login bench
    # finds it (tests/e2e/pressure.sh).
    local qs_pid idle_mb
    qs_pid=$(pgrep -u saman -x quickshell | head -n 1)
    [[ -n $qs_pid ]] || qs_pid=$(pgrep -u saman -x qs | head -n 1)
    if idle_mb=$(e2e_rss_mb "$qs_pid"); then
        say "E2E-TIME shell-idle-rss-mb $idle_mb"
    else
        say "NOTE the shell's memory at idle: no shell process to read (${qs_pid:-none})"
    fi
    # ADR 0411: boot 1 from the kernel's start to greetd (the login
    # screen's service), as systemd stamped it (initrd included); not
    # graphical.target, which this test's own oneshot unit holds until it
    # ends, for the run's speed summary
    # (E2E-TIME kernel-to-greetd-ms); said, not yet held to a budget.
    local greetd_ms
    if greetd_ms=$(e2e_us_to_ms "$(systemctl show -P ActiveEnterTimestampMonotonic greetd.service 2>/dev/null)"); then
        say "E2E-TIME kernel-to-greetd-ms $greetd_ms"
    else
        say "NOTE boot 1: greetd.service has no stamp"
    fi
    local kb
    kb=$(runuser -u saman -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl getoption input:kb_layout 2>&1)
    grep -qE '(^|[^,[:alnum:]])de([^,[:alnum:]]|$)' <<<"$kb" && ! grep -qE 'de,|,de' <<<"$kb" && pass "the desktop types with the keyboard chosen at install (de alone)" ||
        fail "desktop keyboard" "$kb"
    # ADR 0028: the three layers. The machine layer was written by the
    # installer and at this boot; the user layer by setup-user; every
    # section loaded without an error Hyprland reports.
    # shellcheck disable=SC2016  # literal backticks, as simurvan writes them
    local mark='Written by `simurvan machine detect`'
    head -n1 /etc/simurvan/monitors.lua | grep -qF -- "$mark" && head -n1 /etc/simurvan/env.lua | grep -qF -- "$mark" &&
        grep -q '^gpu' /etc/simurvan/machine.txt && systemctl is-enabled --quiet simurvan-machine.service &&
        pass "the machine layer: $(grep -E '^(gpu|screen|quirk)' /etc/simurvan/machine.txt | cut -f1-3 | tr '\t\n' ' ')" ||
        fail "machine layer" "$(ls -la /etc/simurvan; cat /etc/simurvan/machine.txt 2>&1; systemctl status simurvan-machine 2>&1 | head -n5)"
    local f missing=
    for f in monitors env input look apps autostart rules keys bar panels; do
        compgen -G "/home/saman/.config/simurvan/$f.*" >/dev/null || missing+=" $f"
    done
    [[ -z $missing ]] && pass "the user layer: one file per section in ~/.config/simurvan" || fail "user layer" "missing:$missing"
    local cerr
    cerr=$(runuser -u saman -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl configerrors 2>&1)
    echo "--- hyprctl configerrors"$'\n'"$cerr" >>"$STATE/log"
    ! grep -qi 'simurvan' <<<"$cerr" && pass "every section of every layer loaded without a config error" ||
        fail "config errors" "$cerr"
    simurvan doctor 2>&1 | grep -q '^\[ ok \] layers .*system sealed' &&
        pass "doctor reports the layers: $(simurvan doctor 2>&1 | sed -n 's/^\[ ok \] layers *//p')" ||
        fail "doctor layers" "$(simurvan doctor 2>&1 | grep -A1 -E ' (layers|apps) ')"
    [[ -L /usr/lib/simurvan/greeter && $(readlink -f /usr/lib/simurvan/greeter) == /usr/share/simurvan/bin/greeter ]] &&
        cmp -s /usr/share/plymouth/themes/simurvan/simurvan.script /usr/share/simurvan/boot/plymouth/simurvan.script &&
        pass "one home: /usr/lib/simurvan only links into it, Plymouth's copy matches its source" ||
        fail "one home" "$(ls -la /usr/lib/simurvan)"
    local a missing_apps=
    for a in nautilus nvim foot fuzzel git python uv rg fd fzf jq btop podman make gcc; do
        command -v "$a" >/dev/null || missing_apps+=" $a"
    done
    [[ -z $missing_apps ]] && pass "the default apps and developer tools are installed" || fail "default apps" "missing:$missing_apps"
    # Chromium is on the medium since ADR 0233: the install put it there,
    # and simurvan-apps-online, finding it, installs nothing (no update, no
    # snapshot pair of its own) and disables itself.
    local essentials missing_essentials=
    for essentials in chromium lazygit lua-language-server mpv papers ttf-jetbrains-mono-nerd python-debugpy simurvan-nvim yaru-icon-theme adw-gtk-theme; do
        pacman -Q "$essentials" >/dev/null 2>&1 || missing_essentials+=" $essentials"
    done
    [[ -z $missing_essentials ]] && command -v chromium >/dev/null &&
        ! systemctl is-enabled --quiet simurvan-apps-online.service &&
        journalctl -b -u simurvan-apps-online.service --no-pager 2>&1 | grep -q 'installed: chromium' &&
        ! journalctl -b -u simurvan-apps-online.service --no-pager 2>&1 | grep -q 'installing:' &&
        simurvan doctor 2>&1 | grep -E '^\[ ok \] apps ' | grep -vq pending &&
        pass "the essential apps came with the install ($(pacman -Q chromium)); simurvan-apps-online found Chromium and stood down" ||
        fail "essential apps" "missing:$missing_essentials $(journalctl -b -u simurvan-apps-online.service --no-pager 2>&1 | tail -n 30)"
    [[ $(runuser -l saman -c 'xdg-mime query default inode/directory' 2>/dev/null) == org.gnome.Nautilus.desktop ]] &&
        pass "folders open in Nautilus for saman" || fail "xdg default" "$(cat /home/saman/.config/mimeapps.list 2>&1)"
    # ADR 0236: the Yaru icon theme is the default for GTK (its settings
    # and GSettings, which Nautilus reads) and the shell, Adwaita behind it.
    local icon_theme
    icon_theme=$(runuser -u saman -- env HOME=/home/saman gsettings get org.gnome.desktop.interface icon-theme 2>&1)
    [[ $icon_theme == "'Yaru'" ]] && grep -qx 'Inherits=Adwaita,hicolor' /usr/share/icons/Yaru/index.theme &&
        grep -qx 'gtk-icon-theme-name=Yaru' /etc/xdg/gtk-3.0/settings.ini && grep -qx 'gtk-icon-theme-name=Yaru' /etc/xdg/gtk-4.0/settings.ini &&
        pass "ADR 0236: the icon theme is Yaru for saman (GSettings $icon_theme), Adwaita behind it" ||
        fail "ADR 0236 icon theme" "gsettings: $icon_theme; $(grep -h Inherits /usr/share/icons/Yaru/index.theme 2>&1); $(cat /etc/xdg/gtk-3.0/settings.ini 2>&1)"
    # ADR 0237: all supported apps follow the theme. GSettings has the theme's
    # dark or light and the GTK 3 theme Simurvan, drawn over adw-gtk3; GTK
    # 4's file is the theme's render, taken in by the gtk.css placed from
    # skel; imv's config is the theme's; the Qt apps' qt6ct.conf, Zed's
    # settings and qutebrowser's config.py are placed from skel; Chromium's
    # new profiles start on the GTK theme.
    local scheme gtk3 want_scheme
    scheme=$(runuser -u saman -- env HOME=/home/saman gsettings get org.gnome.desktop.interface color-scheme 2>&1)
    gtk3=$(runuser -u saman -- env HOME=/home/saman gsettings get org.gnome.desktop.interface gtk-theme 2>&1)
    want_scheme="'prefer-dark'"
    grep -qF 'themes/adw-gtk3/gtk-3.0/' /home/saman/.local/share/themes/Simurvan/gtk-3.0/gtk.css 2>/dev/null && want_scheme="'prefer-light'"
    [[ $scheme == "$want_scheme" && $gtk3 == "'Simurvan'" ]] &&
        cmp -s <(runuser -u saman -- env HOME=/home/saman simurvan theme render gtk4 2>&1) /home/saman/.config/gtk-4.0/simurvan-theme.css &&
        cmp -s <(runuser -u saman -- env HOME=/home/saman simurvan theme render gtk3 2>&1) /home/saman/.local/share/themes/Simurvan/gtk-3.0/gtk.css &&
        grep -q 'simurvan-theme.css' /home/saman/.config/gtk-4.0/gtk.css &&
        cmp -s <(runuser -u saman -- env HOME=/home/saman simurvan theme render imv 2>&1) /home/saman/.config/imv/config &&
        cmp -s /usr/share/simurvan/skel/qt6ct/qt6ct.conf /home/saman/.config/qt6ct/qt6ct.conf &&
        cmp -s /usr/share/simurvan/skel/zed/settings.json /home/saman/.config/zed/settings.json &&
        cmp -s /usr/share/simurvan/skel/qutebrowser/config.py /home/saman/.config/qutebrowser/config.py &&
        [[ -d /usr/share/themes/adw-gtk3-dark/gtk-3.0 ]] &&
        grep -q '"system_theme": 1' /usr/lib/chromium/initial_preferences &&
        pass "ADR 0237: the apps follow the theme (GSettings $scheme, gtk-theme $gtk3, GTK 4, GTK 3 and imv files the theme's, the Qt, Zed and qutebrowser configs placed)" ||
        fail "ADR 0237 apps" "color-scheme $scheme (want $want_scheme), gtk-theme $gtk3; $(head -n 3 /home/saman/.local/share/themes/Simurvan/gtk-3.0/gtk.css 2>&1); $(cat /home/saman/.config/gtk-4.0/gtk.css 2>&1)"
    # The shell must be on it too: its island and rail are layer surfaces.
    local layers
    for _ in $(seq 1 30); do
        layers=$(runuser -u saman -- env XDG_RUNTIME_DIR="$run" HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl layers 2>&1)
        grep -q 'namespace: simurvan-island' <<<"$layers" && grep -q 'namespace: simurvan-rail' <<<"$layers" && break
        sleep 2
    done
    if grep -q 'namespace: simurvan-island' <<<"$layers" && grep -q 'namespace: simurvan-rail' <<<"$layers"; then
        pass "the shell is on the desktop (island and rail layers)"
        # And on the screen: the rail and the island, judged by their
        # pixels on the host (check_desktop.py).
        sleep 2
        shot desktop
    else
        fail "shell on the desktop" "layers: $layers; qs log: $(runuser -u saman -- env XDG_RUNTIME_DIR="$run" WAYLAND_DISPLAY="$(find "$run" -maxdepth 1 -name "wayland-*" ! -name "*.lock" -printf "%f\n" | head -n1)" qs log -p /usr/share/simurvan/shell 2>&1 | tail -n 40)"
    fi
    # ADR 0015: Simurvan's Quickshell, built against this Qt.
    local qslog
    qslog=$(runuser -u saman -- env XDG_RUNTIME_DIR="$run" WAYLAND_DISPLAY="$(find "$run" -maxdepth 1 -name "wayland-*" ! -name "*.lock" -printf "%f\n" | head -n1)" qs log -p /usr/share/simurvan/shell 2>&1)
    pacman -Qi quickshell 2>/dev/null | grep -q 'Simurvan build' && ! grep -q 'was built against Qt' <<<"$qslog" &&
        pass "Simurvan's Quickshell, built for this Qt ($(pacman -Q quickshell | cut -d' ' -f2), Qt $(pacman -Q qt6-base | cut -d' ' -f2))" ||
        fail "quickshell build" "$(pacman -Qi quickshell | grep -E '^(Version|Description|Depends)'); $(grep 'built against' <<<"$qslog")"
    # ADR 0038, 0040: Simurvan's Hyprland (the vmwgfx handle release, the
    # background first frame) is the one
    # installed, whole, and the one this desktop runs on.
    local hypid hyexe
    hypid=$(pgrep -u saman -x Hyprland | head -n1)
    hyexe=$(readlink -f "/proc/${hypid:-0}/exe" 2>/dev/null)
    if pacman -Qi hyprland 2>/dev/null | grep -q 'Simurvan build' && pacman -Qkk hyprland >/dev/null 2>&1 &&
        grep -aq '\[simurvan\] linux-dmabuf' /usr/bin/Hyprland && grep -aq '\[simurvan\] first frame' /usr/bin/Hyprland && [[ $hyexe == /usr/bin/Hyprland ]]; then
        pass "Simurvan's Hyprland runs the desktop ($(pacman -Q hyprland | cut -d' ' -f2), vmwgfx handle release and background first frame built in)"
    else
        fail "hyprland build" "$(pacman -Qi hyprland 2>&1 | grep -E '^(Version|Description)'); exe: ${hyexe:-none} (pid ${hypid:-none}); $(pacman -Qkk hyprland 2>&1 | tail -n 3)"
    fi
    # ADR 0049: Simurvan's Plymouth (CLOSEFB on quit --retain-splash) and
    # greetd (keep_graphics_mode) are the ones installed, for the boot
    # screen of an encrypted root (the dual-boot run's, ADR 0180); this
    # boot had none, and Plymouth's quit units skipped themselves.
    if pacman -Qi plymouth 2>/dev/null | grep -q 'Simurvan build' && grep -aq '\[simurvan\] CLOSEFB' /usr/lib/plymouth/renderers/drm.so &&
        pacman -Qi greetd 2>/dev/null | grep -q 'Simurvan build' && grep -aq keep_graphics_mode /usr/bin/greetd &&
        [[ $(systemctl show -p ConditionResult --value plymouth-quit.service) == no && $(systemctl show -p ConditionResult --value plymouth-quit-wait.service) == no ]]; then
        pass "Simurvan's Plymouth and greetd are installed ($(pacman -Q plymouth | cut -d' ' -f2), $(pacman -Q greetd | cut -d' ' -f2)); with no boot screen plymouth-quit(-wait) skipped (ADR 0180)"
    else
        fail "boot handoff builds" "$(pacman -Qi plymouth greetd 2>&1 | grep -E '^(Name|Version|Description)'); quit units: $(systemctl show -p ConditionResult plymouth-quit.service plymouth-quit-wait.service 2>&1 | tr '\n' ' ')"
    fi
    {
        echo "--- hyprctl layers"; printf '%s\n' "$layers"
        echo "--- saman's shell log"; runuser -u saman -- env XDG_RUNTIME_DIR="$run" WAYLAND_DISPLAY="$(find "$run" -maxdepth 1 -name "wayland-*" ! -name "*.lock" -printf "%f\n" | head -n1)" qs log --no-color --log-times -vv -p /usr/share/simurvan/shell 2>&1 | tail -n 120
        echo "--- saman's Hyprland log"; tail -n 80 "$run/hypr/$sig/hyprland.log" 2>&1
    } >>"$STATE/log"
    local wl
    wl=$(find "$run" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -printf '%f\n' | head -n1)
    if runuser -u saman -- env XDG_RUNTIME_DIR="$run" WAYLAND_DISPLAY="$wl" grim /tmp/desktop.png 2>/dev/null; then
        install -m644 /tmp/desktop.png "$STATE/desktop.png"
        pass "picture of the desktop after the login (grim)"
    else
        fail "desktop picture" "grim failed on $wl"
    fi
    { journalctl -b -u greetd --no-pager; journalctl -b -t simurvan-session --no-pager; } >>"$STATE/log" 2>&1
    pgrep -x agreety >/dev/null && fail "text login" "the graphical login fell back to agreety" || pass "no fallback to the text login"
    # ADR 0036: on this GPU neither watchdog fires; how long each screen
    # took to show is in the journal.
    local wd
    wd=$(journalctl -b --no-pager -o cat -t simurvan-greeter -t simurvan-shell-watch 2>&1)
    echo "--- watchdogs"$'\n'"$wd" >>"$STATE/log"
    ! grep -q 'drew nothing' <<<"$wd" && grep -q 'login screen is on the screen' <<<"$wd" && grep -q 'shell is on the screen' <<<"$wd" &&
        pass "neither watchdog fired: $(grep -o 'login screen is on the screen ([^)]*)' <<<"$wd" | head -n1); $(grep -o 'shell is on the screen ([^)]*)' <<<"$wd" | head -n1)" ||
        fail "watchdogs" "$wd"
    # QEMU's display has no 3D: machine.txt says so ahead and doctor too
    # (ADR 0050); the GPU job holds that to Mesa's renderer.
    simurvan doctor 2>&1 | grep -q '^\[ ok \] graphics  *drawn in software by the CPU: .* has no 3D' &&
        pass "doctor: graphics drawn in software (no 3D on QEMU's display)" || fail "doctor graphics" "$(simurvan doctor 2>&1 | grep -A1 ' graphics ')"
    # ADR 0050: this boot's login is recorded as graphical, and the login
    # watch found it and started no text login.
    grep -qx $'login\tgraphical' /run/simurvan/login/state && ! systemctl is-active --quiet simurvan-text-login.service &&
        pass "the login is recorded graphical; the login watch left tty1 alone" ||
        fail "login record" "$(cat /run/simurvan/login/state 2>&1); text login: $(systemctl is-active simurvan-text-login.service 2>&1)"
    # ADR 0052: on a display that works, no display fallback, ever.
    [[ ! -e /var/lib/simurvan/display-fallback && $(systemctl show simurvan-display-fallback.service -p ExecMainStartTimestampMonotonic --value) == 0 ]] &&
        ! grep -qw nomodeset /proc/cmdline &&
        pass "no display fallback on a display that works (no record, the unit never ran, no nomodeset)" ||
        fail "display fallback" "$(cat /var/lib/simurvan/display-fallback 2>&1); $(journalctl -b --no-pager -t simurvan-login 2>&1 | tail -n 5); $(cat /proc/cmdline)"
    local gw
    gw=$(journalctl -b "_UID=$(id -u greeter)" -p warning --no-pager -q 2>&1 | grep -E 'xdg-desktop-portal|wireplumber|pipewire' || true)
    [[ -z $gw ]] && pass "the login screen started no portal and no sound server (nothing logged)" || fail "greeter services" "$gw"
    for _ in $(seq 1 20); do pgrep -u saman -x wireplumber >/dev/null && break; sleep 1; done
    pgrep -u saman -x wireplumber >/dev/null && pgrep -u saman -x pipewire >/dev/null &&
        pass "saman's session has its sound server (PipeWire, WirePlumber)" || fail "sound server" "$(pgrep -a -u saman)"
}

# The desktop at work, as a person uses it, after the first boot is judged
# clean (so what the apps log is theirs, not the boot's). Every step is a
# key the host types (qmp_shots.py, E2E-KEYS) on the German keyboard chosen
# at install, and every result is read back from saman's Hyprland
# (hyprctl -j clients, activewindow, activeworkspace, workspaces, layers):
# the keys open the terminal and the file manager, both mapped on
# workspace 1; the focused window floats and tiles again; it goes to
# workspace 2, the view follows the workspace keys, and it comes back; the
# launcher opens and closes; an app's file chooser through the portal
# opens floating and answers; the close key closes both windows. A step
# that fails leaves the screen as it was (shots/desktop-fail-N.png, in the
# screens the run publishes) and Hyprland's view of it in the guest's log.
DESK_FAILS=0
desk_fail() { # desk_fail STEP DETAIL
    local name q
    DESK_FAILS=$((DESK_FAILS + 1))
    name=desktop-fail-$DESK_FAILS
    {
        echo "--- desktop: $1 failed; the screen is shots/$name.png; Hyprland then:"
        for q in activeworkspace activewindow workspaces clients layers; do
            echo "-- hyprctl -j $q"
            as_saman hyprctl -j "$q" 2>&1 | jq -c . 2>&1 | head -c 6000
            echo
        done
    } >>"$STATE/log"
    shot "$name"
    fail "$1" "$2 (screen: shots/$name.png)"
}
ws_windows() { # ws_windows N: how many windows workspace N holds (0 when it does not exist)
    as_saman hyprctl -j workspaces 2>/dev/null | jq -r --argjson n "$1" 'first(.[] | select(.id == $n) | .windows) // 0' 2>/dev/null
}
active_ws() { as_saman hyprctl -j activeworkspace 2>/dev/null | jq -r '.id // empty' 2>/dev/null; }
active_addr() { as_saman hyprctl -j activewindow 2>/dev/null | jq -r '.address // empty' 2>/dev/null; }
ws_of() { # ws_of ADDRESS: the workspace of that window, empty when it has none
    as_saman hyprctl -j clients 2>/dev/null | jq -r --arg a "$1" 'first(.[] | select(.address == $a) | .workspace.id) // empty' 2>/dev/null
}
class_of() { as_saman hyprctl -j clients 2>/dev/null | jq -r --arg a "$1" 'first(.[] | select(.address == $a) | .class) // empty' 2>/dev/null; }
layout_now() { # what the steps below assert on, for a failure's detail
    printf 'active workspace %s, active window %s; workspaces %s; clients %s' "$(active_ws)" "$(active_addr)" \
        "$(as_saman hyprctl -j workspaces 2>&1 | jq -c '[.[] | {id, windows}]' 2>&1)" \
        "$(as_saman hyprctl -j clients 2>&1 | jq -c '[.[] | {class, address, workspace: .workspace.id, floating}]' 2>&1)"
}
# shellcheck disable=SC2329  # the checks are called through wait_until
desktop_actions() {
    local foot naut fa na addr other ws1 out code c asker ns
    as_saman hyprctl -j clients >/dev/null 2>&1 || { fail "desktop actions" "no hyprctl in saman's session"; return; }
    has_foot() { [[ -n $(window foot) ]]; }
    has_nautilus() { [[ -n $(window org.gnome.Nautilus) ]]; }
    say "E2E-KEYS {super-ret}"
    if wait_until 30 has_foot; then
        foot=$(window foot)
        pass "Super+Enter opened the terminal: foot is mapped (pid $(jq -r .pid <<<"$foot"), workspace $(jq -r .workspace.id <<<"$foot"))"
    else
        desk_fail "Super+Enter opens foot" "$(as_saman hyprctl -j clients 2>&1 | head -c 1500)"
    fi
    say "E2E-KEYS {super-e}"
    if wait_until 45 has_nautilus; then
        naut=$(window org.gnome.Nautilus)
        pass "Super+E opened the file manager: Nautilus is mapped (pid $(jq -r .pid <<<"$naut"), workspace $(jq -r .workspace.id <<<"$naut"))"
    else
        desk_fail "Super+E opens Nautilus" "$(as_saman hyprctl -j clients 2>&1 | head -c 1500); $(journalctl -b --no-pager -q _UID="$(id -u saman)" 2>&1 | grep -i nautilus | tail -n 10)"
    fi
    sleep 1   # both drawn
    shot desktop-apps
    fa=$(jq -r '.address // empty' <<<"${foot:-}")
    na=$(jq -r '.address // empty' <<<"${naut:-}")
    if [[ -z $fa || -z $na ]]; then
        fail "desktop keys" "not run: the terminal and the file manager did not both open"
        return
    fi

    # Both on workspace 1, one of them focused: the one the keys below act on.
    addr=$(active_addr)
    other=$fa
    [[ $addr == "$fa" ]] && other=$na
    ws1=$(ws_windows 1)
    if [[ $(ws_of "$fa") == 1 && $(ws_of "$na") == 1 && ($addr == "$fa" || $addr == "$na") ]] && ((ws1 >= 2)); then
        pass "both windows are on workspace 1 ($ws1 windows there, hyprctl -j workspaces), $(class_of "$addr") focused"
    else
        desk_fail "both windows on workspace 1, one focused" "$(layout_now)"
        return
    fi

    # Super+T floats the focused window and Super+T again tiles it.
    floating() { [[ $(active_addr) == "$addr" && $(as_saman hyprctl -j activewindow 2>/dev/null | jq -r '.floating') == "$1" ]]; }
    if floating false; then
        say "E2E-KEYS {super-t}"
        if wait_until 10 floating true; then
            say "E2E-KEYS {super-t}"
            if wait_until 10 floating false; then
                pass "Super+T floated the focused window ($(class_of "$addr")), Super+T again tiled it (hyprctl -j activewindow)"
            else
                desk_fail "Super+T tiles the floating window again" "$(layout_now)"
            fi
        else
            desk_fail "Super+T floats the focused window" "$(layout_now)"
        fi
    else
        desk_fail "the focused window starts tiled" "$(layout_now)"
    fi

    # Super+Shift+2 sends it to workspace 2; Super+1 and Super+2 show each
    # workspace with its own window focused; Super+Shift+1 brings it back.
    moved() { [[ $(ws_of "$addr") == "$1" ]] && (($(ws_windows 1) == ws1 - $2)) && (($(ws_windows 2) == $2)); }
    showing() { [[ $(active_ws) == "$1" && $(active_addr) == "$2" ]]; }
    say "E2E-KEYS {super-shift-2}"
    if ! wait_until 10 moved 2 1; then
        desk_fail "Super+Shift+2 moves the focused window to workspace 2" "$(layout_now)"
    else
        pass "Super+Shift+2 moved $(class_of "$addr") to workspace 2 (workspace 1: $((ws1 - 1)) windows, workspace 2: 1)"
        say "E2E-KEYS {super-1}"
        if ! wait_until 10 showing 1 "$other"; then
            desk_fail "Super+1 shows workspace 1 with $(class_of "$other") focused" "$(layout_now)"
        else
            say "E2E-KEYS {super-2}"
            if ! wait_until 10 showing 2 "$addr"; then
                desk_fail "Super+2 shows workspace 2 with $(class_of "$addr") focused" "$(layout_now)"
            else
                pass "Super+1 showed workspace 1 ($(class_of "$other") focused), Super+2 workspace 2 ($(class_of "$addr") focused) (hyprctl -j activeworkspace, activewindow)"
                say "E2E-KEYS {super-shift-1}"
                if wait_until 10 moved 1 0; then
                    # Whether the view followed the window depends on
                    # the move; Super+1 shows workspace 1 either way.
                    on_one() { [[ $(active_ws) == 1 ]] && [[ $(active_addr) == "$addr" || $(active_addr) == "$other" ]]; }
                    say "E2E-KEYS {super-1}"
                    wait_until 10 on_one &&
                        pass "Super+Shift+1 brought it back: workspace 1 holds $ws1 windows again, workspace 2 is gone" ||
                        desk_fail "Super+1 shows workspace 1 again" "$(layout_now)"
                else
                    desk_fail "Super+Shift+1 brings the window back to workspace 1" "$(layout_now)"
                fi
            fi
        fi
    fi

    # Super+Space opens the launcher: the shell's own menu (its layer
    # simurvan-menu, ADR 0188) while the shell runs, fuzzel's layer only as
    # the fallback without it (keys.lua); Escape closes it. Left open, the
    # menu keeps the keyboard and the next checks type into it. The menu's
    # layer is always there (ADR 0245): closed, on the background level
    # (hyprctl's "0") under every window; open, on the overlay level ("3").
    menu_up() { # menu_up LAYERS-JSON: the shell's menu is on the screen
        jq -e '[.[]?.levels["3"]?[]? | select(.namespace? == "simurvan-menu")] | length > 0' <<<"$1" >/dev/null 2>&1
    }
    launcher() { # launcher up|gone
        local layers p
        layers=$(as_saman hyprctl -j layers 2>/dev/null)
        [[ -n $layers ]] || return 1
        p=$(pgrep -u saman -x fuzzel | head -n1)
        if [[ $1 == gone ]]; then
            [[ -z $p ]] && ! menu_up "$layers"
            return
        fi
        if menu_up "$layers"; then
            ns=simurvan-menu who="the shell's menu"
            return 0
        fi
        [[ -n $p ]] || return 1
        ns=$(jq -r --argjson p "$p" 'first(.. | objects | select(.pid? == $p) | .namespace) // empty' <<<"$layers" 2>/dev/null)
        who=fuzzel
        [[ -n $ns ]]
    }
    launcher_state() { # what is up now, for a failure
        echo "fuzzel: $(pgrep -a -u saman -x fuzzel); layers: $(as_saman hyprctl -j layers 2>&1 | jq -c '[.. | objects | select(.namespace?) | .namespace]' 2>&1)"
    }
    ns='' who=''
    say "E2E-KEYS {super-space}"
    if wait_until 20 launcher up; then
        sleep 1   # it takes the keyboard
        say "E2E-KEYS {esc}"
        wait_until 10 launcher gone &&
            pass "Super+Space opened the launcher ($who, layer '$ns' on the screen), Escape closed it" ||
            desk_fail "Escape closes the launcher" "$(launcher_state)"
    else
        desk_fail "Super+Space opens the launcher" "$(launcher_state); $(journalctl -b --no-pager -q _UID="$(id -u saman)" 2>&1 | grep -i -E 'fuzzel|launcher|simurvan-menu' | tail -n 5)"
    fi

    # An app's file chooser through the portal (xdg-desktop-portal and its
    # GTK back end): the dialog maps floating (rules.lua), Escape closes it,
    # the portal answers the app that no file was chosen. The asking app
    # stays on the bus meanwhile.
    install -m755 /root/e2e/portal_chooser.py /tmp/e2e-portal_chooser.py
    rm -f /tmp/e2e-portal.out
    as_saman python3 /tmp/e2e-portal_chooser.py 60 >/tmp/e2e-portal.out 2>&1 &
    asker=$!
    asked() { grep -q '^request ' /tmp/e2e-portal.out 2>/dev/null; }
    has_chooser() { [[ -n $(window xdg-desktop-portal-gtk) ]]; }
    if wait_until 30 asked && wait_until 30 has_chooser; then
        local afloat
        afloat=$(window xdg-desktop-portal-gtk | jq -r '.floating')
        # Wholly on its screen (rules.lua centres it and caps its size): a
        # chooser taller than the screen opened with its title above the top
        # edge (at y=-212, 1203x972, run 153731463710).
        local onscreen
        onscreen=$(jq -n --argjson w "$(window xdg-desktop-portal-gtk)" --argjson m "$(as_saman hyprctl -j monitors 2>/dev/null)" \
            '($m[] | select(.id == $w.monitor)) as $s | ($s.width / $s.scale) as $sw | ($s.height / $s.scale) as $sh
             | $w.at[0] >= $s.x and $w.at[1] >= $s.y and $w.at[0] + $w.size[0] <= $s.x + $sw and $w.at[1] + $w.size[1] <= $s.y + $sh' 2>/dev/null)
        sleep 1   # the dialog takes the keyboard
        say "E2E-KEYS {esc}"
        answered() { grep -q '^response \|^no response' /tmp/e2e-portal.out 2>/dev/null; }
        wait_until 30 answered
        code=$(sed -n 's/^response //p' /tmp/e2e-portal.out)
        # Escape closes the dialog without a choice: Response 2 from
        # xdg-desktop-portal-gtk (its dialog's delete event; run
        # 47098594508), 1 from a back end that cancels; 0 would mean a
        # file was chosen.
        [[ $code == 1 || $code == 2 ]] && [[ $afloat == true ]] && [[ $onscreen == true ]] && ! has_chooser &&
            pass "a portal file chooser answered: its dialog was mapped floating and wholly on the screen (xdg-desktop-portal-gtk), Escape closed it, the app got Response $code (no file chosen)" ||
            desk_fail "portal file chooser answers" "$(cat /tmp/e2e-portal.out); floating: $afloat; on the screen: $onscreen; monitors: $(as_saman hyprctl -j monitors 2>&1 | jq -c '[.[] | {id, x, y, width, height, scale}]' 2>&1); dialog still mapped: $(window xdg-desktop-portal-gtk)"
    else
        desk_fail "portal file chooser" "$(cat /tmp/e2e-portal.out 2>&1); $(as_saman hyprctl -j clients 2>&1 | jq -c '[.[] | {class, mapped}]' 2>&1); $(journalctl -b --no-pager -q _UID="$(id -u saman)" 2>&1 | grep -i portal | tail -n 15)"
    fi
    kill "$asker" 2>/dev/null
    wait "$asker" 2>/dev/null

    # Super+Q closes the focused window, twice: both are gone.
    gone() { [[ -z $(ws_of "$1") ]]; }
    local first
    first=$(active_addr)
    if [[ $first == "$fa" || $first == "$na" ]]; then
        local second=$fa
        [[ $first == "$fa" ]] && second=$na
        say "E2E-KEYS {super-q}"
        if wait_until 10 gone "$first" && wait_until 5 showing 1 "$second"; then
            say "E2E-KEYS {super-q}"
            wait_until 10 gone "$second" &&
                pass "Super+Q closed the focused window, then the other (both gone from hyprctl -j clients)" ||
                desk_fail "Super+Q closes the second window" "$(layout_now)"
        else
            desk_fail "Super+Q closes the focused window and focuses the other" "$(layout_now)"
        fi
    else
        desk_fail "a window of the two focused before Super+Q" "$(layout_now)"
    fi
    # Leave the session as it was for the rest of this boot.
    for c in foot org.gnome.Nautilus; do
        out=$(window "$c" | jq -r '.pid // empty')
        [[ -n $out ]] && kill "$out" 2>/dev/null
    done
    { echo "--- desktop actions: clients"; as_saman hyprctl -j clients 2>&1 | jq -c '[.[] | {class, workspace: .workspace.id, mapped}]'; } >>"$STATE/log" 2>&1
}

# The first boot after the install, as the person sees it: nothing failed,
# nothing logged at error level or worse (kernel, drivers, firmware,
# services), and the network came up through NetworkManager by itself.
# The test's own unit is left out: it is still starting.
# The kernel's errors of this boot. Known and harmless, kept out with the
# reason: the kernel says at error level that the CPU offers no Intel TDX
# (a host feature for confidential VMs) on every machine without it, this
# VM included.
kernel_errors() {
    journalctl -b -k -p err --no-pager -q -o short-monotonic 2>&1 |
        grep -v -e 'virt/tdx: TDX not supported by the host platform' || true
}

# One line systemd itself logs at error level now and then, harmless and
# known upstream, kept out only with its proof. Ten seconds after the
# login (logind's UserStopDelaySec) logind stops the greeter user's
# manager, user@<greeter>.service, and ends the logind session that
# manager has. Its PAM helper, (sd-pam), closes its PAM session at the
# same moment, and pam_systemd asks logind to release a session logind has
# just removed: "ReleaseSession failed: io.systemd.Login.NoSuchSession".
# A race between two cleanups of the same session, inside systemd
# (pam_systemd and logind), not an order of greetd's: systemd/systemd
# pull request 36848 ("pam_systemd: don't warn if the logind session to
# release doesn't exist (anymore)", open) describes it; users of other
# distributions with other greeters log the same line. ISO E2E run
# 47102265032 had it (53.5 s, 10 s after the login at 43.5 s). The line
# is let through only when it is exactly that one, from the greeter's
# (sd-pam) (journal field _UID), and logind holds no session of the
# greeter afterwards and its manager has stopped: nothing was left behind.
RELEASE_RACE='pam_systemd(systemd-user:session): Varlink call io.systemd.Login.ReleaseSession failed: io.systemd.Login.NoSuchSession'
release_race_proven() { # release_race_proven LINE: 0 when LINE is that race, harmless
    local line=$1 pid guid
    [[ $line == *" (sd-pam)["*"]: $RELEASE_RACE" ]] || return 1
    pid=${line##*"(sd-pam)["}
    pid=${pid%%]*}
    [[ $pid =~ ^[0-9]+$ ]] || return 1
    guid=$(id -u greeter 2>/dev/null) || return 1
    journalctl -b -q --no-pager -o export "_PID=$pid" "_UID=$guid" -p err 2>/dev/null |
        grep -qxF "MESSAGE=$RELEASE_RACE" || return 1
    # The stop that logged it ends within moments: at most 10 s.
    local _
    for _ in $(seq 1 20); do
        if ! loginctl list-sessions --no-legend 2>/dev/null | awk '{print $3}' | grep -qx greeter &&
            [[ $(systemctl show -P ActiveState "user@$guid.service" 2>/dev/null) == inactive ]]; then
            return 0
        fi
        sleep 0.5
    done
    return 1
}
service_errors() { # the first boot's errors, the proven race left out (and said)
    local line
    while IFS= read -r line; do
        [[ -n $line ]] || continue
        if release_race_proven "$line"; then
            say "NOTE systemd's known ReleaseSession race at the greeter's manager stop (systemd PR 36848), proven harmless: ${line%%:*}" >&2
            continue
        fi
        printf '%s\n' "$line"
    done < <(journalctl -b -p err --no-pager -q -o short-monotonic _TRANSPORT=syslog + _TRANSPORT=journal + _TRANSPORT=stdout 2>&1 |
        grep -v -e 'iso-e2e' -e 'iso-guest' || true)
}

clean_boot() {
    local failed errs kerr i net
    # Boot is over when no job but this test's own is queued.
    for i in $(seq 1 120); do
        systemctl list-jobs --no-legend --plain 2>/dev/null | grep -vq iso-e2e || break
        sleep 1
    done
    failed=$(systemctl list-units --failed --no-legend --plain 2>&1)
    [[ -z $failed ]] && pass "no unit failed on the installed system's first boot" ||
        fail "failed units" "$failed $(systemctl status --failed --no-pager --lines=5 2>&1 | head -n 40)
when: $(journalctl -b -o short-monotonic --no-pager -q -u systemd-vconsole-setup -u simurvan-console-font -u plymouth-quit -u greetd 2>&1 | head -n 40)"
    kerr=$(kernel_errors)
    [[ -z $kerr ]] && pass "the kernel logged no error (drivers, firmware, file systems)" ||
        fail "kernel errors" "$kerr"
    errs=$(service_errors)
    [[ -z $errs ]] && pass "no service logged an error on the first boot" || fail "service errors" "$errs"
    for i in $(seq 1 60); do
        net=$(nmcli -t -f STATE general 2>/dev/null)
        [[ $net == connected ]] && break
        sleep 1
    done
    [[ $net == connected ]] && systemctl is-active --quiet NetworkManager.service &&
        pass "NetworkManager connected by itself ($(nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null | grep ':connected' | tr '\n' ' ')after ${i}s)" ||
        fail "network" "state=$net $(nmcli -t device 2>&1 | tr '\n' ' ') $(journalctl -b -u NetworkManager --no-pager | tail -n 15)"
    { echo "--- journal -p warning (first boot)"; journalctl -b -p warning --no-pager -q -o short-monotonic; } >>"$STATE/log" 2>&1
}

# ADR 0035: the fallback image beside the autodetected one reaches the disk
# and types on any machine (every storage and input driver), carries only
# this machine's GPU driver (QEMU's standard VGA: bochs) and no other GPU's
# driver or firmware, and stays within its budget (FALLBACK_BUDGET in
# crates/simurvan-system/src/state.rs).
FALLBACK_BUDGET=$((80 << 20))
fallback_image_ok() {
    local img=/boot/initramfs-linux-fallback.img list builtin size mod missing='' foreign
    [[ -f $img ]] || { fail "fallback image" "no $img: $(find /boot -maxdepth 1 -printf '%f ')"; return; }
    size=$(stat -c %s -- "$img")
    list=$(lsinitcpio -l "$img" 2>&1)
    builtin=$(cat "/usr/lib/modules/$(uname -r)/modules.builtin" 2>/dev/null)
    for mod in bochs ahci nvme virtio_blk virtio_scsi sd_mod sr_mod usb_storage uas xhci_pci ehci_pci \
        sdhci_pci mmc_block usbhid hid_generic virtio_input atkbd i8042; do
        grep -qE "/${mod//_/[-_]}\.ko(\.(zst|xz|gz))?\$" <<<"$list" ||
            grep -qE "/${mod//_/[-_]}\.ko\$" <<<"$builtin" || missing+=" $mod"
    done
    foreign=$(grep -E '/kernel/drivers/gpu/drm/(.*/)?(amdgpu|i915|xe|nouveau|radeon)\.ko|^usr/lib/firmware/(amdgpu|i915|xe|nvidia|radeon)/' <<<"$list" | head -n 3 | tr '\n' ' ')
    [[ -z $missing && -z $foreign ]] && ((size <= FALLBACK_BUDGET)) &&
        pass "the fallback image is $size bytes ($((size >> 20)) MiB of its $((FALLBACK_BUDGET >> 20)) MiB budget, $(grep -c '\.ko' <<<"$list") modules): every disk and keyboard driver, bochs, no other GPU's driver or firmware" ||
        fail "fallback image" "$size bytes (budget $FALLBACK_BUDGET); missing:${missing:- none}; other GPUs: ${foreign:-none}"
    grep -qE "$FALLBACK_TITLE" /boot/limine/limine.conf &&
        grep -qx '    module_path: boot():/initramfs-linux-fallback.img' /boot/limine/limine.conf &&
        pass "Limine has the fallback entry" || fail "fallback entry" "$(grep -A6 fallback /boot/limine/limine.conf)"
}

stage1() {
    say "boot 1: the fresh install"
    login_screen
    panels_up
    clean_boot
    desktop_actions
    # Every panel by its keys, its devices made here (ADR 0228).
    panels_e2e
    local secs o doc
    secs=$(cat "$STATE/install-seconds" 2>/dev/null || echo 99999)
    ((secs < 900)) && pass "installed from the ISO in ${secs}s (< 15 min)" || fail "install time" "${secs}s"
    [[ $(findmnt -no FSROOT /) == /@ ]] && pass "root is the subvolume @" || fail "root subvolume" "$(findmnt -no FSROOT /)"
    [[ $(findmnt -no FSROOT /.snapshots) == /@snapshots ]] && pass "/.snapshots is @snapshots" || fail "@snapshots"
    # ADR 0088: the root file system fills its partition and fstab names
    # its own UUID, whether step 7 made it or wrote the block image, gave it
    # a UUID of its own (metadata_uuid then the image's) and grew it.
    local rdev psize fsize ruuid how
    rdev=$(findmnt -no SOURCE / | sed 's/\[.*//')
    psize=$(blockdev --getsize64 "$rdev" 2>/dev/null)
    fsize=$(btrfs inspect-internal dump-super "$rdev" 2>/dev/null | awk '$1 == "dev_item.total_bytes" {print $2}')
    ruuid=$(findmnt -no UUID /)
    how="made at install"
    btrfs inspect-internal dump-super "$rdev" 2>/dev/null | awk '$1 == "metadata_uuid" {exit $2 == "00000000-0000-0000-0000-000000000000"}' &&
        how="written from the block image, its UUID its own"
    [[ $psize =~ ^[0-9]+$ && $fsize =~ ^[0-9]+$ ]] && ((fsize <= psize && psize - fsize < 1048576)) &&
        [[ -n $ruuid ]] && awk '$2 == "/" {print $1}' /etc/fstab | grep -qxF "UUID=$ruuid" &&
        pass "the root file system fills its partition ($((fsize >> 20)) MiB) and fstab names its UUID ($how)" ||
        fail "root file system size or UUID" "partition $psize, file system $fsize, UUID $ruuid, fstab $(awk '$2 == "/" {print $1}' /etc/fstab)"
    [[ -d /sys/firmware/efi && -f /boot/limine/limine.conf && -f /boot/EFI/simurvan/BOOTX64.EFI && -f /boot/EFI/BOOT/BOOTX64.EFI ]] &&
        cmp -s /boot/EFI/simurvan/BOOTX64.EFI /usr/share/limine/BOOTX64.EFI && efibootmgr | grep -q 'Simurvan' &&
        pass "booted by UEFI through Limine ($(pacman -Q limine)), firmware entry Simurvan" || fail "Limine" "$(efibootmgr 2>&1 | head -n5); $(ls /boot/EFI/* 2>&1)"
    efivar LoaderEntrySelected >"$STATE/normal-entry"
    [[ $(cat "$STATE/normal-entry") == Simurvan ]] &&
        pass "Limine booted the normal entry (LoaderEntrySelected=Simurvan, the menu of ADR 0178)" || fail "normal entry" "$(cat "$STATE/normal-entry")"
    grep -qx '/Simurvan' /boot/limine/limine.conf && grep -qx '/Advanced options' /boot/limine/limine.conf &&
        grep -qx '//Previous kernel (A)' /boot/limine/limine.conf && grep -qx '//New kernel (trial)' /boot/limine/limine.conf &&
        efivar_list LoaderEntries | grep -qx Advanced-options.New-kernel--trial- &&
        pass "the installed menu: Simurvan, then the rest in Advanced options; Limine lists the trial by its path" ||
        fail "installed menu" "$(grep '^/' /boot/limine/limine.conf | tr '\n' ' ') entries=$(efivar_list LoaderEntries | tr '\n' ' ')"
    [[ -z $(efivar LoaderEntryDefault) ]] && pass "no default override after the install" || fail "default after install" "$(efivar LoaderEntryDefault)"
    simurvan_slots_ok && pass "both fallback slots hold the installed kernel, verified" || fail "slots" "$(ls -la /boot/simurvan/slot-* 2>&1)"
    fallback_image_ok
    [[ -f /var/lib/simurvan/installed ]] && pass "the installer verified the system before the reboot" || fail "installer marker"
    # ADR 0025: what the system was installed from, and that it was good.
    # ADR 0146: with which key signed it (an E2E ISO's is a throwaway key).
    head -n1 /var/log/simurvan/medium.txt 2>/dev/null | grep -qx 'state=good' &&
        grep -qx 'signer=other' /var/log/simurvan/medium.txt &&
        pass "the install medium's good verdict went with the system, its key not the release key" || fail "medium record" "$(cat /var/log/simurvan/medium.txt 2>&1)"
    # ADR 0025 decision 3: the hardware report went with it, with no stop line.
    head -n1 /var/log/simurvan/hardware.txt 2>/dev/null | grep -q '^# Simurvan hardware report' &&
        grep -qP '^ok\tfirmware\tUEFI$' /var/log/simurvan/hardware.txt &&
        ! grep -q '^stop' /var/log/simurvan/hardware.txt &&
        pass "the hardware report went with the system (UEFI, no stop)" || fail "hardware record" "$(cat /var/log/simurvan/hardware.txt 2>&1)"
    # ADR 0042 H2a: the hardware plan's record went with it; this VM (virtio
    # GPU, a hypervisor CPU) gets no GPU driver, no microcode row, no
    # kernel argument, no module file and no module built on the machine
    # (ADR 0068), and nothing fell back. The
    # pattern names every package the hardware table can give (ADR 0044:
    # a unit test, hardware_install.rs, holds it to the table).
    jq -e '.format == 4 and .source == "image"
        and ([.plan.packages[] | select(test("nvidia|vulkan|intel-media|libva|ucode|thermald|vpl-gpu|libcamera|iio-sensor|bolt|linux-firmware|framework|asusctl|libsmbios|open-vm-tools|dkms|linux-headers"))] | length) == 0
        and ((.plan.dkms // []) | length) == 0
        and (.plan.nonfree | length) == 0 and (.nonfree | length) == 0 and .nonfree_repo == null
        and (.added | length) == 0 and (.cmdline | length) == 0
        and (.cached | length) == 0 and (.later | length) == 0
        and (.fallback | length) == 0
        and (.kernel_cmdline | type) == "string"' /var/lib/simurvan/hardware-plan.json >/dev/null 2>&1 &&
        [[ ! -e /etc/modprobe.d/simurvan-hardware.conf ]] &&
        pass "the hardware plan's record went with the system (no GPU driver for this VM, nothing fell back)" ||
        fail "hardware plan record" "$(head -c 3000 /var/lib/simurvan/hardware-plan.json 2>&1)"
    # ADR 0045: nothing left for the first boot, so its timer is not
    # enabled, and doctor's hardware check says the plan is whole.
    ! systemctl is-enabled --quiet simurvan-hardware-later.timer 2>/dev/null &&
        [[ ! -e /var/lib/simurvan/hardware-later.state ]] &&
        pass "nothing of the hardware plan waits for a network (no simurvan-hardware-later timer)" ||
        fail "hardware later" "$(systemctl is-enabled simurvan-hardware-later.timer 2>&1; cat /var/lib/simurvan/hardware-later.state 2>&1)"
    # ADR 0027 decision 2: the install's journal went with the system and
    # ends with the install finished.
    tail -n1 /var/log/simurvan/install.jsonl 2>/dev/null | grep -q '"event":"installed"' &&
        ! grep -q '"event":"out-of-order"' /var/log/simurvan/install.jsonl &&
        pass "the install journal went with the system and ends installed" || fail "install journal" "$(tail -n3 /var/log/simurvan/install.jsonl 2>&1)"
    # The system as installed (installer comparison, gap 8): a snapshot
    # snapper never cleans up, with the kernel a rollback to it needs.
    f=$(simurvan rollback --list 2>/dev/null | awk '/Simurvan as installed/ {print $1; exit}')
    [[ -n $f ]] && compgen -G "/.snapshots/$f/snapshot/var/lib/simurvan/boot/vmlinuz-*" >/dev/null &&
        [[ -e /.snapshots/$f/snapshot/var/lib/simurvan/installed ]] &&
        pass "the system as installed is snapshot $f, with its kernel, for rollback --factory" || fail "factory snapshot" "$(simurvan rollback --list 2>&1 | tr '\n' ';')"
    doc=$(simurvan doctor 2>&1)
    printf '%s\n' "$doc" >>"$STATE/log"
    grep -q '^\[ ok \] rollback' <<<"$doc" && grep -q '^\[ ok \] update' <<<"$doc" &&
        ! grep -q '^\[FAIL\]' <<<"$doc" && pass "doctor: no failures, rollback and update ok" || fail "doctor" "$(grep -v '^\[ ok' <<<"$doc" | tr '\n' ';')"
    # ADR 0045: nothing of the hardware plan waits on this VM.
    grep -qE '^\[ ok \] hardware +the hardware plan is on this machine' <<<"$doc" &&
        pass "doctor: the hardware plan is on this machine" || fail "doctor hardware" "$(grep hardware <<<"$doc")"
    # Limine's four states, read from the real firmware (ADR 0021): the
    # pinned package, the config, the firmware entry in BootOrder, and
    # LoaderInfo saying this boot came through it.
    local pin
    pin=$(awk '$1 == "limine" { print $2 }' /usr/lib/simurvan-snapshot/pins 2>/dev/null)
    grep -q '^\[ ok \] boot .*firmware entry in order.*this boot came through Limine' <<<"$doc" &&
        [[ -n $pin && $(pacman -Q limine | cut -d' ' -f2) == "$pin" ]] &&
        pass "doctor: Limine installed as pinned ($pin), configured, registered in BootOrder, running" ||
        fail "Limine state" "pin=${pin:-none} $(pacman -Q limine 2>&1); $(grep boot <<<"$doc")"
    systemctl is-enabled simurvan-update-recover.service >/dev/null 2>&1 && [[ -f /etc/snapper/filters/simurvan.txt ]] &&
        pass "recovery service enabled, snapper filter in place" || fail "recovery service / filter"
    # (stdout only: until the first update pacman warns that the [simurvan]
    # database is not downloaded yet)
    [[ $(pacman -Qqo /usr/bin/simurvan 2>/dev/null) == simurvan ]] && pacman -Qkk simurvan >/dev/null 2>&1 &&
        pass "simurvan is installed as its package, every file intact" || fail "simurvan package" "$(pacman -Qkk simurvan 2>&1 | tail -n3)"
    id saman >/dev/null 2>&1 && pass "user saman exists" || fail "user"
    Hyprland --version >/dev/null 2>&1 && qs --version >/dev/null 2>&1 &&
        pass "Hyprland and qs start" || fail "desktop programs" "$(Hyprland --version 2>&1 | head -n1); $(qs --version 2>&1 | head -n1)"
    cmp -s /boot/vmlinuz-linux /var/lib/simurvan/boot/vmlinuz-linux &&
        cmp -s /boot/initramfs-linux.img /var/lib/simurvan/boot/initramfs-linux.img &&
        pass "the root holds a copy of the kernel files" || fail "kernel copy"
    installer_dry_run
    repo_installed

    # ADR 0029: a fresh install already has every state fact.
    o=$(out_of simurvan state --check)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && cmdlines_have fbcon=nodefer && cmdlines_have initramfs_async=0 && systemctl is-enabled --quiet fstrim.timer &&
        grep -q '^\[ ok \] state' <<<"$doc" &&
        pass "state: a fresh install has every fact (fbcon=nodefer, fstrim.timer)" || fail "state after install" "$o"
    # The same machine as an older install left it; the real update below
    # brings it forward.
    state_old
    o=$(out_of simurvan state --check)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q '^cmdline .*next update' <<<"$o" && grep -q '^fstrim .*next update' <<<"$o" &&
        grep -q '^fallback .*next update' <<<"$o" &&
        grep -q '^\[warn\] state .*not up to date' <<<"$(simurvan doctor 2>&1)" &&
        pass "state: an older machine's facts are named, and doctor warns" || fail "state of an older machine" "$o"

    # A real update from the Arch mirrors and the simurvan repository. The
    # simurvan under test must stay: its pkgver counts the commits of the PR
    # merge (full checkout), so it is never older than anything published
    # from main; were it replaced, the rest of this test would run another
    # build.
    local tested
    tested=$(pacman -Q simurvan 2>/dev/null)
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && pass "real update from the mirrors: $(grep -m1 -E '^(Updated|Nothing|Everything)' <<<"$o")" || fail "real update" "$o"
    grep -q '^State: cmdline' <<<"$o" && grep -q '^State: fstrim' <<<"$o" && grep -q '^State: fallback' <<<"$o" &&
        [[ -f /boot/initramfs-linux-fallback.img ]] && cmdlines_have fbcon=nodefer && cmdlines_have initramfs_async=0 &&
        systemctl is-enabled --quiet fstrim.timer && [[ ! -e /var/lib/simurvan/update/limine.conf.before ]] &&
        grep -q 'exit=0' <<<"$(out_of simurvan state --check)" &&
        pass "state: the update brought the older machine forward, inside its snapshot pair" ||
        fail "state converged" "$o $(grep cmdline /boot/limine/limine.conf | head -n2)"
    repo_synced
    nonfree_paths /root/e2e/repo.conf /usr/share/simurvan/bin/pacman-repo /usr/share/simurvan/config/hardware.toml repo_frozen_conf
    [[ $(pacman -Q simurvan 2>/dev/null) == "$tested" ]] && pass "the simurvan under test is still installed ($tested)" ||
        fail "simurvan under test replaced" "$tested -> $(pacman -Q simurvan 2>&1)"
    [[ ! -e /boot/simurvan/armed ]] && { [[ -z $(efivar LoaderEntryDefault) ]] || { [[ -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)"; }; } &&
        pass "after the update: no slot armed; the normal entry is the default (or a new kernel waits for its trial)" || fail "fallback disarmed" "$(efivar LoaderEntryDefault) $(efivar LoaderEntryOneShot)"

    # Canary updates against a local repository.
    e2e_repo_only
    publish 1
    pacman -Sy --noconfirm e2e-canary >>"$STATE/log" 2>&1 && simurvan boot backup >>"$STATE/log" 2>&1 &&
        pass "canary 1 installed" || fail "canary 1"
    sha /boot/initramfs-linux.img >"$STATE/initramfs.orig"

    publish 2
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    local pre
    pre=$(sed -nE 's/^Updated\. Snapshots ([0-9]+) \(before\).*/\1/p' <<<"$o")
    if grep -q 'exit=0' <<<"$o" && [[ $(canary) == 2-1 && -n $pre ]] &&
        [[ $(sha /boot/initramfs-linux.img) != $(cat "$STATE/initramfs.orig") ]]; then
        pass "B good update kept (snapshot $pre)"
        echo "$pre" >"$STATE/pre_b"
        [[ -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)" && next_slot "$(efivar LoaderEntryDefault)" &&
            pass "B the changed initramfs gets a trial boot; the previous one stays the default" || fail "B trial" "$(efivar LoaderEntryDefault) $(efivar LoaderEntryOneShot)"
    else
        fail "B good update" "$o"
    fi
    sha /boot/initramfs-linux.img >"$STATE/initramfs.v2"

    publish 4
    # The update that is undone converges the state first: the undo must
    # put the Limine config (outside every snapshot) and the unit back.
    state_old
    sha /boot/limine/limine.conf >"$STATE/limine.old"
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q 'initramfs-linux.img is missing' <<<"$o" && [[ $(canary) == 2-1 ]] &&
        [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.v2") ]] &&
        pass "D deleted initramfs detected and undone, /boot restored" || fail "D undo" "$o"
    [[ $(sha /boot/limine/limine.conf) == $(cat "$STATE/limine.old") ]] && ! systemctl is-enabled --quiet fstrim.timer &&
        [[ ! -e /var/lib/simurvan/update/limine.conf.before ]] &&
        pass "D the undo put the Limine config and fstrim.timer back as they were" ||
        fail "D state undo" "$(grep cmdline /boot/limine/limine.conf | head -n2); $(systemctl is-enabled fstrim.timer 2>&1)"
    # The update built a fallback image before it was undone (ADR 0035): no
    # entry names it after the undo, so it must not stay on the EFI partition.
    [[ ! -e /boot/initramfs-linux-fallback.img ]] && ! grep -qE "$FALLBACK_TITLE" /boot/limine/limine.conf &&
        pass "D the undo left no fallback image the update built" ||
        fail "D stale fallback image" "$(ls -la /boot/initramfs-linux-fallback.img 2>&1)"

    o=$(out_of simurvan rollback "$(cat "$STATE/pre_b" 2>/dev/null || echo 0)")
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.orig") ]] &&
        pass "H rollback to before B prepared" || fail "H rollback" "$o"
    next_boot 2
}

# Audit LOGIN-TAB: a password shown with Tab on the login screen is shown
# for that attempt only. Boot 2's login screen, where nobody logs in: the
# runner types the same characters three times (E2E-KEYS) and takes the
# screen each time: typed (dots), shown with Tab (gilt), and typed
# again after Return gave the shown password in and PAM refused it (it is
# not saman's password). check_reveal.py on the runner judges the three
# (iso-x86_64.sh). One refusal, well under pam_faillock's lockout; nothing
# logs in on this boot.
greeter_keys() {
    local i t
    for i in $(seq 1 90); do
        pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null && break
        sleep 1
    done
    pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null ||
        { fail "LOGIN-TAB: the login screen is not up on boot 2" "$(journalctl -b -u greetd --no-pager 2>&1 | tail -n 10)"; return; }
    sleep 4   # the field takes focus, the Simurgh and its field have faded in
    # Each line waits for the runner's pass over the serial log before the
    # next: keys and the screen after them are never taken in one pass.
    say "E2E-KEYS abcd"
    sleep 3
    shot greeter-keys-hidden
    say "E2E-KEYS {tab}"
    sleep 3
    shot greeter-keys-shown
    t=$(date +%s)
    say "E2E-KEYS {ret}"
    local end=$((SECONDS + 30)) refused=0
    while ((SECONDS < end)); do
        if journalctl -b -q --no-pager -S "@$t" 2>/dev/null | grep -q 'authentication failure.*user=saman'; then
            refused=1
            break
        fi
        sleep 0.5
    done
    if ((refused)); then
        pass "LOGIN-TAB: the password given in while shown was refused by PAM"
    else
        fail "LOGIN-TAB: no refusal from PAM after Return" "$(journalctl -b -q --no-pager -S "@$t" 2>&1 | tail -n 15)"
    fi
    sleep 6   # PAM's delay after a failure, then greetd's answer to the screen
    say "E2E-KEYS abcd"
    sleep 3
    shot greeter-keys-after-wrong
    say "E2E-KEYS {esc}"
}

stage2() {
    say "boot 2: after the rollback"
    [[ $(findmnt -no FSROOT /) == /@ ]] && pass "root is the subvolume @" || fail "root subvolume"
    [[ $(canary) == 1-1 ]] && pass "packages as before B (canary 1-1)" || fail "rolled back packages" "$(canary)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.orig") ]] && pass "the snapshot's initramfs booted" || fail "rolled back /boot"
    is_normal "$(efivar LoaderEntrySelected)" && pass "booted the normal entry" || fail "entry after rollback" "$(efivar LoaderEntrySelected)"

    # ADR 0029: this boot came from the older machine's config (D put it
    # back), so the running kernel lacks the parameter.
    ! grep -qwE 'fbcon=nodefer|initramfs_async=0' /proc/cmdline && grep -q '^cmdline .*next update' <<<"$(simurvan state)" &&
        pass "state: booted as an older machine (no fbcon=nodefer)" || fail "state before I" "$(cat /proc/cmdline); $(simurvan state 2>&1)"
    greeter_keys
    publish 2
    local o
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 2-1 ]] && pass "I update works after the rollback" || fail "I update" "$o"
    grep -q '^State: cmdline' <<<"$o" && grep -q 'reboot when convenient' <<<"$o" && cmdlines_have fbcon=nodefer && cmdlines_have initramfs_async=0 &&
        grep -q '^cmdline .*reboot: fbcon=nodefer' <<<"$(simurvan state)" &&
        pass "state: I brought the parameter; it waits for the next boot" || fail "state after I" "$o $(simurvan state 2>&1)"
    sha /boot/initramfs-linux.img >"$STATE/initramfs.i"

    # J. power cut half way through pacman, after the initramfs is gone.
    publish 5
    echo 3 >"$STATE/stage"
    sync
    rm -f /run/e2e-in-scriptlet
    simurvan update -y >>"$STATE/log" 2>&1 &
    local waited=0
    while [[ ! -e /run/e2e-in-scriptlet ]] && ((waited < 600)); do sleep 1; waited=$((waited + 1)); done
    [[ -e /run/e2e-in-scriptlet ]] || { fail "J reach the middle of pacman"; finish; }
    grep -q '^phase=pacman$' /var/lib/simurvan/update/journal && pass "J the journal says pacman" || fail "J journal"
    [[ ! -e /boot/initramfs-linux.img ]] && pass "J the normal entry cannot boot now (no initramfs)" || fail "J canary 5"
    [[ -e /boot/simurvan/armed && -z $(efivar LoaderEntryOneShot) ]] && next_slot "$(efivar LoaderEntryDefault)" &&
        pass "J the previous kernel's slot is the default while pacman runs" || fail "J slot armed" "$(efivar LoaderEntryDefault) $(efivar LoaderEntryOneShot)"
    esp_state "J, page cache, just before the power cut"
    e2e_boot_record "$STATE/journal" "${JOURNAL_NAME:-unknown}"
    sync "$STATE/log"
    say "E2E-STAGE-DONE 2"
    # Let the serial line drain first: the runner waits for that marker,
    # and sysrq b resets at once (a run lost it as "E2E-S").
    sleep 3
    echo 1 >/proc/sys/kernel/sysrq
    echo b >/proc/sysrq-trigger
    sleep 60
}

stage3() {
    say "boot 3: after the power cut"
    esp_state "boot 3, as it came back from the disk"
    is_slot "$(efivar LoaderEntrySelected)" &&
        pass "K Limine booted the previous kernel's slot" || fail "K fallback boot" "$(efivar LoaderEntrySelected)"
    local j i
    j=$(cat /var/lib/simurvan/update/journal 2>/dev/null)
    printf '%s\n' "$j" >>"$STATE/log"
    journalctl -b -u simurvan-update-recover.service --no-pager >>"$STATE/log" 2>&1
    grep -q '^phase=finished$' <<<"$j" && grep -q 'undone' <<<"$j" && pass "K the boot service undid the update" || fail "K recovery" "$j"
    [[ $(canary) == 2-1 ]] && pass "K packages as before the cut" || fail "K packages" "$(canary)"
    grep -qw fbcon=nodefer /proc/cmdline && grep -qw initramfs_async=0 /proc/cmdline && grep -q 'exit=0' <<<"$(out_of simurvan state --check)" &&
        pass "state: the parameter I brought is in the running kernel (slot entry too); every fact holds" ||
        fail "K state" "$(cat /proc/cmdline); $(simurvan state 2>&1)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.i") ]] && pass "K the normal initramfs is back" || fail "K /boot"
    [[ ! -e /var/lib/pacman/db.lck ]] && pass "K pacman's stale lock is gone" || fail "K db.lck"
    # The undo put back the kernel files of update I, whose trial was
    # still pending when J started: they wait for that trial again, with
    # the slot (which booted) as the default. This boot is not the trial:
    # its boot check, after the recovery, must not call it failed.
    for i in $(seq 1 60); do
        systemctl list-jobs --no-legend --plain 2>/dev/null | grep -q simurvan-boot-check || break
        sleep 1
    done
    [[ ! -e /boot/simurvan/armed && -e /boot/simurvan/trial && ! -e /boot/simurvan/trial-failed ]] &&
        next_trial "$(efivar LoaderEntryOneShot)" && next_slot "$(efivar LoaderEntryDefault)" &&
        pass "K update I's untried kernel files wait for their trial again, the slot stays the default" ||
        fail "K disarm" "default=$(efivar LoaderEntryDefault) oneshot=$(efivar LoaderEntryOneShot) $(ls /boot/simurvan)"
    grep -q '^\[ ok \] update' <<<"$(simurvan doctor 2>&1)" && pass "K doctor: no unfinished update" || fail "K doctor"
    next_boot 4
}

stage4() {
    say "boot 4: a normal boot after the recovery"
    local i
    is_trial "$(efivar LoaderEntrySelected)" && pass "L Limine started the trial of update I's kernel files" || fail "L entry" "$(efivar LoaderEntrySelected)"
    for i in $(seq 1 60); do [[ -e /boot/simurvan/trial ]] || break; sleep 1; done
    [[ ! -e /boot/simurvan/trial && ! -e /boot/simurvan/trial-failed && -z $(efivar LoaderEntryDefault) ]] &&
        pass "L the trial confirmed them: the normal entry is the default" || fail "L boot check" "$(journalctl -b -u simurvan-boot-check.service --no-pager | tail -n3)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.i") ]] && pass "L with the restored initramfs" || fail "L initramfs"
    # The boot check takes the trial file away while it still holds the
    # update lock; it is waited for, as at boot 3, so the recovery below
    # is not refused as "another update is running".
    for i in $(seq 1 60); do
        systemctl list-jobs --no-legend --plain 2>/dev/null | grep -q simurvan-boot-check || break
        sleep 1
    done
    local o
    o=$(out_of simurvan update --recover)
    grep -q 'exit=0' <<<"$o" && grep -q 'No unfinished update' <<<"$o" && pass "L nothing left to recover" || fail "L recover" "$o"
    # M. A good update that changes the initramfs: its first boot is a trial.
    publish 6
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 6-1 ]] && [[ -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)" &&
        pass "M update kept; its new initramfs waits for a trial boot" || fail "M update" "$o $(efivar LoaderEntryOneShot)"
    sha /boot/initramfs-linux.img >"$STATE/initramfs.m"
    esp_state "M, before the trial"
    next_boot 5
}

stage5() {
    say "boot 5: the trial of the new initramfs"
    esp_state "boot 5"
    is_trial "$(efivar LoaderEntrySelected)" && pass "N Limine booted the trial entry once (LoaderEntryOneShot=$(efivar LoaderEntrySelected))" || fail "N trial boot" "$(efivar LoaderEntrySelected)"
    local i
    for i in $(seq 1 60); do [[ -e /boot/simurvan/trial ]] || break; sleep 1; done
    journalctl -b -u simurvan-boot-check.service --no-pager >>"$STATE/log" 2>&1
    [[ ! -e /boot/simurvan/trial && -z $(efivar LoaderEntryDefault) && -z $(efivar LoaderEntryOneShot) && ! -e /boot/simurvan/trial-failed ]] &&
        pass "N simurvan-boot-check confirmed the new initramfs: the normal entry is the default" || fail "N boot check" "$(journalctl -b -u simurvan-boot-check.service --no-pager | tail -n3)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.m") ]] && pass "N running the updated initramfs" || fail "N initramfs"
    refusals
    # S. A corrupted kernel image (zeros, not empty): Limine would stop at
    # "Invalid kernel signature" and wait for a key, so the health check
    # must catch it and the update be undone before any reboot.
    local ksha
    ksha=$(sha /boot/vmlinuz-linux)
    publish 9
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q 'is not a Linux kernel image' <<<"$o" && [[ $(canary) == 6-1 ]] &&
        [[ $(sha /boot/vmlinuz-linux) == "$ksha" && -z $(efivar LoaderEntryOneShot) ]] &&
        pass "S a corrupted kernel image was caught and undone, /boot restored, no trial armed" || fail "S corrupted kernel" "$o"
    # Q. An update whose initramfs cannot boot, though the health check sees
    # a non-empty file: its trial boot panics (panic=10), and the firmware's
    # next boot must be the previous kernel's slot, with nobody's help.
    publish 8
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 8-1 && -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)" &&
        pass "Q an unbootable initramfs passes the health check and waits for its trial" || fail "Q update" "$o $(efivar LoaderEntryOneShot)"
    efivar LoaderEntryDefault >"$STATE/q-default"
    esp_state "Q, before the trial that must fail"
    # The runner: the next boot ends in a panic, without this script.
    say "E2E-NEXT-BOOT-FAILS"
    next_boot 6
}

# P. The update refuses before anything changes when the EFI partition is
# full, read-only, unmounted, or its Limine config would break the next
# boot: a `default_entry` would decide what boots instead of the
# LoaderEntryDefault variable the fallback and the trial set (ADR 0021,
# ADR 0131; a missing `timeout:` is Simurvan's line and is written back).
refusals() {
    local o snaps before_sha
    publish 7
    snaps=$(snapper --no-dbus -c root list 2>/dev/null | wc -l)
    before_sha=$(sha /boot/initramfs-linux.img)
    # Exit 2: refused before anything was done (simurvan's code for a
    # layout, space or config problem, sys_cmds.rs).
    # what_changed prints each fact that is not as it was, so a red run says
    # which one (a bare "unchanged" failing told nothing: main's ISO E2E #339).
    what_changed() {
        local v
        v=$(canary); [[ $v == 6-1 ]] || printf 'canary=%s ' "$v"
        [[ ! -e /boot/simurvan/armed ]] || printf 'armed '
        v=$(efivar LoaderEntryDefault); [[ -z $v ]] || printf 'LoaderEntryDefault=%s ' "$v"
        v=$(snapper --no-dbus -c root list 2>/dev/null | wc -l); [[ $v == "$snaps" ]] || printf 'snapshots=%s(was %s) ' "$v" "$snaps"
        v=$(sha /boot/initramfs-linux.img); [[ $v == "$before_sha" ]] || printf 'initramfs=%s(was %s) ' "${v:-missing}" "$before_sha"
    }
    unchanged() { # nothing installed, armed or snapshotted
        [[ -z $(what_changed) ]]
    }
    local avail
    avail=$(df -B1 --output=avail /boot | tail -n1)
    dd if=/dev/zero of=/boot/e2e-fill bs=1M count=$(((avail >> 20) - 4)) status=none 2>>"$STATE/log"
    sync
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q 'MiB free' <<<"$o" && unchanged &&
        pass "P a full EFI partition: the update refuses, nothing changed" || fail "P full ESP" "$o"
    rm -f /boot/e2e-fill
    sync
    mount -o remount,ro /boot
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    mount -o remount,rw /boot
    grep -q 'exit=1' <<<"$o" && grep -q 'read-only' <<<"$o" && unchanged &&
        pass "P a read-only EFI partition: the update refuses, nothing changed" || fail "P read-only ESP" "$o"
    umount /boot
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    local d
    d=$(simurvan doctor 2>&1)
    mount /boot
    grep -q 'exit=1' <<<"$o" && grep -q 'nothing is mounted there' <<<"$o" && unchanged &&
        grep -q '^\[FAIL\] boot .*nothing is mounted there' <<<"$d" &&
        pass "P an unmounted EFI partition: the update refuses, doctor says so" || fail "P unmounted ESP" "$o; $(grep boot <<<"$d"); changed: $(what_changed)"
    cp /boot/limine/limine.conf "$STATE/limine.conf.good"
    sed -i '/^timeout:/a default_entry: 2' /boot/limine/limine.conf
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    cp "$STATE/limine.conf.good" /boot/limine/limine.conf
    sync
    grep -q 'exit=2' <<<"$o" && grep -q 'default_entry' <<<"$o" && unchanged &&
        pass "P a Limine config that would decide the boot default: the update refuses, nothing changed" || fail "P invalid config" "$o; changed: $(what_changed)"
    grep -q '^\[ ok \] boot' <<<"$(simurvan doctor 2>&1)" && pass "P doctor: the boot check is ok again" || fail "P doctor after"
}

stage6() {
    say "boot 7: after the trial boot that panicked"
    esp_state "boot 7"
    local sel i
    sel=$(efivar LoaderEntrySelected)
    is_slot "$sel" && [[ $sel == "$(cat "$STATE/q-default")" ]] &&
        pass "R the firmware's next boot was the previous kernel's slot ($sel), by itself" || fail "R fallback" "selected=$sel default=$(cat "$STATE/q-default")"
    ! grep -q 'rd.emergency=reboot' /proc/cmdline && pass "R not the trial entry" || fail "R cmdline" "$(cat /proc/cmdline)"
    # A failed trial is recorded only when Limine is proved to have offered
    # it (ADR 0059 decision 9): Limine started this boot, and the menu it
    # published (LoaderEntries) had the trial entry.
    [[ $(efivar LoaderInfo) == "Limine "* ]] && efivar_list LoaderEntries | grep -qxE 'Advanced-options\.New-kernel--trial-|simurvan-trial' &&
        pass "R this boot came through Limine, whose menu offered the trial entry ($(efivar LoaderInfo))" ||
        fail "R trial offered" "info=$(efivar LoaderInfo) entries=$(efivar_list LoaderEntries | tr '\n' ' ')"
    for i in $(seq 1 60); do [[ -e /boot/simurvan/trial-failed ]] && break; sleep 1; done
    journalctl -b -u simurvan-boot-check.service --no-pager >>"$STATE/log" 2>&1
    [[ -e /boot/simurvan/trial-failed && ! -e /boot/simurvan/trial ]] &&
        pass "R simurvan-boot-check recorded the failed trial: $(cat /boot/simurvan/trial-failed)" || fail "R boot check" "$(journalctl -b -u simurvan-boot-check.service --no-pager | tail -n3)"
    local d
    d=$(simurvan doctor 2>&1)
    printf '%s\n' "$d" >>"$STATE/log"
    grep -q '^\[FAIL\] boot .*did not boot' <<<"$d" && grep -q 'rollback' <<<"$d" &&
        pass "R doctor names the failed kernel and the way back" || fail "R doctor" "$(grep -A1 boot <<<"$d")"
    # R2. An update that brings nothing new, while the failed trial is on
    # record: the kernel that failed is still the current entry's, and it is
    # never tried again (ADR 0057; audit SYS-01). No one-shot, no trial; the
    # slot that booted stays the default; the failure stays on record.
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 8-1 ]] &&
        [[ -z $(efivar LoaderEntryOneShot) && ! -e /boot/simurvan/trial && ! -e /boot/simurvan/armed ]] &&
        [[ $(efivar LoaderEntryDefault) == "$sel" && -e /boot/simurvan/trial-failed ]] &&
        pass "R2 an update with nothing new never arms the failed kernel's trial again; $sel stays the default" ||
        fail "R2 no new kernel after a failed trial" "$o default=$(efivar LoaderEntryDefault) oneshot=$(efivar LoaderEntryOneShot) trial=$(ls /boot/simurvan)"
    # T. The fix, while the failed trial is on record and the previous
    # kernel's slot is the default: that slot (it booted) stays the
    # fallback, untouched; the rebuilt initramfs gets its own trial.
    local slot_dir before
    slot_dir=/boot/simurvan/slot-${sel##*-}
    before=$(sha256sum "$slot_dir"/* | sha256sum)
    publish 10
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 10-1 ]] &&
        [[ $(efivar LoaderEntryDefault) == "$sel" && -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)" &&
        [[ $(sha256sum "$slot_dir"/* | sha256sum) == "$before" ]] &&
        pass "T the fix keeps the slot that booted ($sel) as the fallback, untouched, and waits for its trial" ||
        fail "T fix after a failed trial" "$o default=$(efivar LoaderEntryDefault) oneshot=$(efivar LoaderEntryOneShot)"
    sha /boot/initramfs-linux.img >"$STATE/initramfs.t"
    esp_state "T, before the trial of the fix"
    next_boot 8
}

# Arch's linux package: the snapshot's release and the one before it
# (kernels.env, from fetch-kernels.sh on the runner).
kernels() {
    # shellcheck source=/dev/null
    source "$POOL/kernels.env"
}
# The release a kernel image names in its setup header (`uname -r`).
image_release() {
    local ptr
    ptr=$(od -An -tu2 -j526 -N2 "$1" 2>/dev/null | tr -d ' ')
    [[ -n $ptr && $ptr != 0 ]] || return 1
    dd if="$1" bs=1 skip=$((ptr + 512)) count=64 status=none 2>/dev/null | tr '\0' '\n' | head -n1 | cut -d' ' -f1
}
efivar_set() { # efivar_set NAME VALUE: a Boot Loader Interface variable (UTF-16LE)
    local f=/sys/firmware/efi/efivars/$1-$EFI_GUID
    local tmp
    [[ -e $f ]] && chattr -i "$f"
    # efivarfs takes a variable in one write(2): attributes and value
    # written apart fail with EIO (a run lost boot 11's one-shot so).
    tmp=$(mktemp)
    { printf '\x07\x00\x00\x00'; printf '%s\0' "$2" | iconv -f UTF-8 -t UTF-16LE; } >"$tmp"
    cat "$tmp" >"$f"
    rm -f "$tmp"
    [[ $(efivar "$1") == "$2" ]]
}
modules_dir_ok() { # the modules of release $1 are whole: index, drivers
    [[ -s /usr/lib/modules/$1/modules.dep && -d /usr/lib/modules/$1/kernel/drivers ]]
}

stage8() {
    say "boot 8: the trial of the fix"
    esp_state "boot 8"
    local i d
    is_trial "$(efivar LoaderEntrySelected)" && pass "T Limine booted the fix's trial" || fail "T trial boot" "$(efivar LoaderEntrySelected)"
    for i in $(seq 1 60); do [[ -e /boot/simurvan/trial ]] || break; sleep 1; done
    [[ ! -e /boot/simurvan/trial && ! -e /boot/simurvan/trial-failed && -z $(efivar LoaderEntryDefault) ]] &&
        pass "T the fix's trial confirmed: the failed trial is answered, the normal entry is the default" ||
        fail "T boot check" "$(ls /boot/simurvan); $(journalctl -b -u simurvan-boot-check.service --no-pager | tail -n3)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.t") ]] && pass "T running the rebuilt initramfs" || fail "T initramfs"
    d=$(simurvan doctor 2>&1)
    printf '%s\n' "$d" >>"$STATE/log"
    grep -q '^\[ ok \] boot' <<<"$d" && pass "T doctor: the boot check is ok again" || fail "T doctor" "$(grep -A1 boot <<<"$d")"
    ! grep -q '^\[FAIL\]' <<<"$d" && pass "X doctor: no failures after every canary update, undo, rollback, power cut and failed trial" ||
        fail "X doctor after the canary chain" "$(grep -v '^\[ ok' <<<"$d" | tr '\n' ';')"
    finish
}

# The kernel chain's first boot, on the fresh install (its own layer).
# Setup, not under test: the previous release of Arch's linux package, so
# that the snapshot's own release is a real kernel update.
kernel_setup() {
    say "boot 8 (kernel chain): the fresh install, set up for a real kernel update"
    local o
    kernels
    real_repos
    [[ $(uname -r) == "$NEW_REL" ]] || fail "U setup" "running $(uname -r), the snapshot's linux is $NEW_REL"
    pacman-key --verify "$POOL/$OLD_PKG.sig" "$POOL/$OLD_PKG" >>"$STATE/log" 2>&1 &&
        pacman-key --verify "$POOL/$NEW_PKG.sig" "$POOL/$NEW_PKG" >>"$STATE/log" 2>&1 &&
        pass "U both linux packages carry valid signatures from Arch's keyring" || fail "U package signatures"
    o=$(out_of pacman -U --noconfirm "$POOL/$OLD_PKG")
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(pacman -Q linux | cut -d' ' -f2) == "$OLD_VER" ]] && [[ $(image_release /boot/vmlinuz-linux) == "$OLD_REL" ]] ||
        fail "U setup: install linux $OLD_VER" "$o"
    # The kernel that runs now lost its package: its modules stay, kept.
    [[ -e /usr/lib/modules/$NEW_REL/.simurvan-kept && ! -e /usr/lib/modules/$NEW_REL/pkgbase ]] && modules_dir_ok "$NEW_REL" &&
        pass "U the running kernel's modules are kept after its package went ($NEW_REL)" ||
        fail "U kept modules" "$(find "/usr/lib/modules/$NEW_REL" -maxdepth 1 -printf "%f " 2>\&1)"
    next_boot 9
}

stage9() {
    say "boot 9: a real kernel update"
    kernels
    local o before_mods
    [[ $(uname -r) == "$OLD_REL" ]] && pass "U running Arch's linux $OLD_VER ($OLD_REL)" || fail "U running kernel" "$(uname -r)"
    before_mods=$(find "/usr/lib/modules/$OLD_REL" -type f -name '*.ko*' -printf '%P %s\n' | sort | sha256sum)
    e2e_repo_only
    publish 10
    cp "$POOL/$NEW_PKG" "$POOL/$NEW_PKG.sig" "$REPO/"
    repo-add -q "$REPO/e2e.db.tar.gz" "$REPO/$NEW_PKG"
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(pacman -Q linux | cut -d' ' -f2) == "$NEW_VER" && $(image_release /boot/vmlinuz-linux) == "$NEW_REL" ]] &&
        [[ -e /boot/simurvan/trial ]] && next_trial "$(efivar LoaderEntryOneShot)" &&
        pass "V simurvan update installed linux $NEW_VER; its first boot is a trial" ||
        fail "V real kernel update" "$o"
    grep -qi 'reboot' <<<"$o" && pass "V the update says to reboot (the running kernel's package is gone)" || fail "V reboot notice" "$o"
    [[ -e /usr/lib/modules/$OLD_REL/.simurvan-kept && ! -e /usr/lib/modules/$OLD_REL/pkgbase ]] &&
        [[ $(find "/usr/lib/modules/$OLD_REL" -type f -name '*.ko*' -printf '%P %s\n' | sort | sha256sum) == "$before_mods" ]] &&
        pass "V the previous kernel's modules are all still there, kept ($OLD_REL)" ||
        fail "V kept modules" "$(find "/usr/lib/modules/$OLD_REL" -maxdepth 1 -printf "%f " 2>\&1)"
    [[ -e /usr/lib/modules/$NEW_REL/pkgbase && ! -e /usr/lib/modules/$NEW_REL/.simurvan-kept ]] && modules_dir_ok "$NEW_REL" &&
        pass "V the new kernel's modules belong to its package again" || fail "V new modules" "$(find "/usr/lib/modules/$NEW_REL" -maxdepth 1 -printf "%f " 2>\&1)"
    [[ ! -e /usr/lib/modules/.simurvan-keep ]] && pass "V nothing left in the staging copy" || fail "V staging" "$(ls /usr/lib/modules/.simurvan-keep)"
    efivar LoaderEntryDefault >"$STATE/v-default"
    esp_state "V, before the new kernel's trial"
    real_repos
    next_boot 10
}

stage10() {
    say "boot 10: the new kernel's trial"
    kernels
    local i slot_old s d
    is_trial "$(efivar LoaderEntrySelected)" && [[ $(uname -r) == "$NEW_REL" ]] &&
        pass "V the trial runs the new kernel ($NEW_REL)" || fail "V trial" "$(efivar LoaderEntrySelected) $(uname -r)"
    for i in $(seq 1 60); do [[ -e /boot/simurvan/trial ]] || break; sleep 1; done
    [[ ! -e /boot/simurvan/trial && -z $(efivar LoaderEntryDefault) ]] &&
        pass "V the new kernel confirmed: the normal entry is the default" || fail "V boot check" "$(journalctl -b -u simurvan-boot-check.service --no-pager | tail -n3)"
    [[ -z $(systemctl list-units --failed --no-legend --plain) ]] && pass "V no unit failed on the new kernel" ||
        fail "V failed units" "$(systemctl list-units --failed --no-legend --plain)"
    d=$(simurvan doctor 2>&1)
    printf '%s\n' "$d" >>"$STATE/log"
    ! grep -q '^\[FAIL\]' <<<"$d" && pass "V doctor: no failures on the new kernel" || fail "V doctor" "$(grep -v '^\[ ok' <<<"$d" | tr '\n' ';')"
    # The slot armed for the update holds the previous kernel: its modules
    # are still needed and kept.
    slot_old=''
    for s in a b; do
        [[ $(image_release "/boot/simurvan/slot-$s/vmlinuz-linux") == "$OLD_REL" ]] && slot_old=$s
    done
    [[ -n $slot_old && -e /usr/lib/modules/$OLD_REL/.simurvan-kept ]] &&
        pass "V slot $slot_old starts $OLD_REL, whose modules stay kept" || fail "V slot of the previous kernel" "$(ls -la /boot/simurvan/slot-*)"
    echo "$slot_old" >"$STATE/slot-old"
    # The slot's initramfs must be the one built for its kernel.
    local ik
    ik=$(lsinitcpio -a "/boot/simurvan/slot-$slot_old/initramfs-linux.img" 2>/dev/null | sed -n 's/^.*[Kk]ernel: *//p' | head -n1)
    [[ -n $slot_old && $ik == "$OLD_REL" ]] && pass "V slot $slot_old's initramfs was built for $OLD_REL" ||
        fail "V slot initramfs" "kernel ${ik:-unknown}, slot kernel $OLD_REL"
    # Boot 11 also writes Limine's and the kernel's own messages to the
    # serial port, so a boot that ends before userspace still says why.
    # Test-only: boot 12 puts the config back before anything checks it.
    cp /boot/limine/limine.conf "$STATE/limine.conf"
    sed -i -e '0,/^timeout:/s//serial: yes\n&/' -e 's/^\(    cmdline: .*\)$/\1 console=ttyS0,115200 loglevel=6/' /boot/limine/limine.conf &&
        sync -f /boot/limine/limine.conf && grep -qx 'serial: yes' /boot/limine/limine.conf ||
        fail "V serial log for boot 11" "$(head -n4 /boot/limine/limine.conf)"
    slot_id "$slot_old" >"$STATE/slot-old-id"
    efivar_set LoaderEntryOneShot "$(cat "$STATE/slot-old-id")" ||
        fail "V one-shot to the previous kernel's slot" "$(efivar LoaderEntryOneShot)"
    next_boot 11
}

stage11() {
    say "boot 11: the previous kernel's slot"
    kernels
    local i net
    [[ $(efivar LoaderEntrySelected) == "$(cat "$STATE/slot-old-id")" && $(uname -r) == "$OLD_REL" ]] &&
        pass "W the previous kernel's slot booted ($OLD_REL)" || fail "W slot boot" "$(efivar LoaderEntrySelected) $(uname -r)"
    # Its modules load from the root: the network card's driver (not in
    # the initramfs) and one loaded by hand.
    for i in $(seq 1 60); do
        net=$(nmcli -t -f STATE general 2>/dev/null)
        [[ $net == connected ]] && break
        sleep 1
    done
    lsmod | grep -q '^virtio_net' && [[ $net == connected ]] &&
        pass "W the network card's driver loaded from the kept modules, connected" || fail "W network on the previous kernel" "state=$net $(lsmod | head -n 20 | tr '\n' ' ')"
    modprobe dummy 2>>"$STATE/log" && lsmod | grep -q '^dummy' && pass "W modprobe loads a module of $OLD_REL" ||
        fail "W modprobe" "$(modprobe -v dummy 2>&1)"
    local kerr
    kerr=$(kernel_errors)
    [[ -z $kerr ]] && pass "W the kernel logged no error" || fail "W kernel errors" "$kerr"
    next_boot 12
}

stage12() {
    say "boot 12: the normal entry again"
    kernels
    cp "$STATE/limine.conf" /boot/limine/limine.conf && sync -f /boot/limine/limine.conf ||
        fail "X restore Limine's config" "$(ls -la "$STATE/limine.conf" 2>&1)"
    local d
    is_normal "$(efivar LoaderEntrySelected)" && [[ $(uname -r) == "$NEW_REL" ]] &&
        pass "X the normal entry starts the new kernel ($NEW_REL)" || fail "X normal entry" "$(efivar LoaderEntrySelected) $(uname -r)"
    d=$(simurvan doctor 2>&1)
    printf '%s\n' "$d" >>"$STATE/log"
    ! grep -q '^\[FAIL\]' <<<"$d" && pass "X doctor: no failures" || fail "X doctor" "$(grep -v '^\[ ok' <<<"$d" | tr '\n' ';')"
    # ADR 0045, 0046, 0029: a row's settings through the later path, last,
    # so nothing above sees the row this test writes.
    hws_boot12 && next_boot 13
    finish
}

stage13() {
    say "boot 13: rolled back to before the update that applied the row's settings"
    say "NOTE boot 13 came through $(efivar LoaderEntrySelected), running $(uname -r)"
    hws_boot13
    simurvan doctor >>"$STATE/log" 2>&1
    finish
}

# simurvan-apps-online installs Chromium through simurvan update at boot;
# a stage starts only once it is done, so the two never meet at the update
# lock (the order a person sees too: the boot's own work, then theirs).
apps_online_settled() {
    local i
    systemctl is-enabled --quiet simurvan-apps-online.service || return 0
    for i in $(seq 1 900); do
        # Ran and ended in this boot (it may not have started yet). A
        # success disables the unit, and systemd then unloads it, which
        # resets its exit timestamp to 0: disabled and inactive is done too.
        if ! systemctl is-active --quiet simurvan-apps-online.service; then
            [[ $(systemctl show -P ExecMainExitTimestampMonotonic simurvan-apps-online.service) != 0 ]] && return 0
            systemctl is-enabled --quiet simurvan-apps-online.service || return 0
        fi
        ((i % 60)) || say "waiting for simurvan-apps-online ($i s)"
        sleep 1
    done
    return 1
}
apps_online_settled || fail "apps-online still running after 900 s" \
    "$(journalctl -b -u simurvan-apps-online.service --no-pager 2>&1 | tail -n 40)"

# Which chain this disk runs (ADR 0037): fixed at its first boot, the same
# at every boot after it.
chain=$(cat "${CREDENTIALS_DIRECTORY:-/nonexistent}/simurvan.e2e.chain" 2>/dev/null)
if [[ $chain != canary && $chain != kernel ]]; then
    fail "chain" "'$chain': iso-x86_64.sh passes simurvan.e2e.chain (canary or kernel)"
    finish
fi
[[ -s $STATE/chain ]] || echo "$chain" >"$STATE/chain"
if [[ $(cat "$STATE/chain") != "$chain" ]]; then
    fail "chain" "this disk runs the $(cat "$STATE/chain") chain, this boot was given $chain"
    finish
fi
stage=$(cat "$STATE/stage" 2>/dev/null || echo 1)
# This boot's record (e2e_boot_record): the runner copies it as
# journal-<chain>-stage<n>.log. Stage n is the runner's boot n but for the
# kernel chain's first boot (stage 1, its boot 8) and the canary's stage 6
# (boot 7: boot 6 panics before any script runs).
JOURNAL_NAME=$chain-stage$stage
# Boot 1 (the canary chain's stage 1) is watched from the boot screen to
# the desktop (ADR 0041): nothing on tty1 until the desktop is up.
if [[ $chain == canary && $stage == 1 ]]; then
    E2E_TTY1=0
fi
# Every boot: the boot screen let go at once (greetd waits for it; a hung
# quit would hold the login screen back up to Plymouth's 20 s). Measured
# 76 to 168 ms on all 13 boots of run 47446034111, console=ttyS0 or not.
if v=$(e2e_boot_screen_quit 5000); then pass "the boot screen let go: $v"; else fail "boot screen quit" "$v"; fi
if [[ $chain == kernel ]]; then
    case $stage in
        1) kernel_setup ;;
        9) stage9 ;;
        10) stage10 ;;
        11) stage11 ;;
        12) stage12 ;;
        13) stage13 ;;
        *) fail "kernel chain" "no stage $stage"; finish ;;
    esac
    exit 0
fi
case $stage in
    1) stage1 ;;
    2) stage2 ;;
    3) stage3 ;;
    4) stage4 ;;
    5) stage5 ;;
    6) stage6 ;;
    8) stage8 ;;
    *) fail "canary chain" "no stage $stage"; finish ;;
esac
