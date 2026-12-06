#!/usr/bin/env bash
# Unit tests for the installer's read-only and bookkeeping logic.
# Runs anywhere (no Arch needed): every check reads a fake root.
set -Euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
export TMP  # steps run in a process of their own (step_isolated)
trap 'rm -rf -- "$TMP"' EXIT

export NO_COLOR=1
export SIMURVAN_ROOT="$TMP/root"
export SIMURVAN_STATE_DIR="$TMP/state"
# shellcheck source=../installer/install.sh
source "$ROOT_DIR/installer/install.sh"
set +e  # the installer enables errexit; tests check statuses themselves
trap - ERR

PASS=0 FAIL=0
expect() { # expect <0|1> <description> <command...>
    local want=$1 desc=$2
    shift 2
    "$@" >/dev/null 2>&1
    local got=$?
    ((got != 0)) && got=1
    if ((got == want)); then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s (want %s, got %s)\n' "$desc" "$want" "$got"
    fi
}

mk_root() {
    rm -rf -- "$SIMURVAN_ROOT"
    mkdir -p "$SIMURVAN_ROOT/etc" "$SIMURVAN_ROOT/proc/self" "$SIMURVAN_ROOT/sys/firmware/efi"
    printf 'NAME="Arch Linux"\nID=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
    printf '/dev/sda2 / btrfs rw,subvol=/@ 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
}

# --- os ---
mk_root
expect 0 "arch passes" preflight_os
printf 'ID="ubuntu"\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "ubuntu fails" preflight_os
printf 'ID=endeavouros\nID_LIKE=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "derivatives fail in the installer" preflight_os
rm "$SIMURVAN_ROOT/etc/os-release"
expect 1 "missing os-release fails" preflight_os

# --- uefi ---
mk_root
expect 0 "uefi passes" preflight_uefi
rmdir "$SIMURVAN_ROOT/sys/firmware/efi"
expect 1 "bios fails" preflight_uefi

# --- root fs ---
mk_root
expect 0 "btrfs root passes" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / ext4 rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "ext4 root fails" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / btrfs rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 0 "last / entry wins" preflight_root_fs
printf 'proc /proc proc rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "no / entry fails" preflight_root_fs

# --- network ---
# Packages come from pacman's mirrorlist, so the check asks those servers
# (core.db, the first thing pacman fetches), not archlinux.org's website:
# on 2026-12-06 archlinux.org failed TLS while the mirrors served, and the
# check refused an install that would have worked. A stand-in curl answers
# per host from $TMP/net-hosts ("host exit http_code").
netstub=$TMP/netstub
mkdir -p "$netstub" "$SIMURVAN_ROOT/etc/pacman.d"
cat >"$netstub/curl" <<'S'
#!/usr/bin/env bash
url=${!#}
echo "$url" >>"$TMP/net-asked"
host=${url#https://}; host=${host%%/*}
read -r _ rc code < <(grep "^$host " "$TMP/net-hosts" || echo "x 6 000")
case " $* " in *" -w "*) printf '%s' "$code" ;; esac
exit "$rc"
S
chmod +x "$netstub/curl"
net() { PATH="$netstub:$PATH" SIMURVAN_NET_RETRY_DELAY=0 preflight_network; }
# shellcheck disable=SC2016 # $repo and $arch are pacman's, written literally
printf '# comment\n#Server = https://off.example/$repo/os/$arch\nServer = https://dead.example/$repo/os/$arch\nServer = https://good.example/archlinux/$repo/os/$arch\n' \
    >"$SIMURVAN_ROOT/etc/pacman.d/mirrorlist"
printf 'archlinux.org 35 000\ndead.example 28 000\ngood.example 0 200\n' >"$TMP/net-hosts"
: >"$TMP/net-asked"
expect 0 "a mirror answers while archlinux.org is down: passes" net
expect 0 "the answering mirror was asked for core.db" grep -qx "https://good.example/archlinux/core/os/$(uname -m)/core.db" "$TMP/net-asked"
expect 1 "a commented-out Server is not asked" grep -q off.example "$TMP/net-asked"
printf 'archlinux.org 0 200\ndead.example 28 000\ngood.example 7 000\n' >"$TMP/net-hosts"
expect 1 "no mirror answers: fails, even with archlinux.org up" net
printf 'good.example 0 404\n' >"$TMP/net-hosts"
expect 1 "an HTTP error from the mirror is not an answer" net
rm "$SIMURVAN_ROOT/etc/pacman.d/mirrorlist"
printf 'archlinux.org 0 200\n' >"$TMP/net-hosts"
expect 0 "no mirrorlist: archlinux.org answering passes" net
printf 'archlinux.org 35 000\n' >"$TMP/net-hosts"
expect 1 "no mirrorlist and archlinux.org down: fails" net
SIMURVAN_OFFLINE=1 expect 0 "SIMURVAN_OFFLINE skips the check" net

# --- package list ---
pkg_line=$(read_packages | tr '\n' ' ')
expect 0 "package list has snapper" grep -q 'snapper ' <<<"$pkg_line"
expect 1 "package list has no comments" grep -q '#' <<<"$pkg_line"

# --- step runner ---
# A step runs in a process of its own (step_isolated): it counts in a file.
runs() { [[ -f $TMP/runs ]] && wc -l <"$TMP/runs" || echo 0; }
count_step() { echo run >>"$TMP/runs"; }
failing_step() { return 1; }
DRY_RUN=0
run_step demo count_step "demo" >/dev/null
run_step demo count_step "demo" >/dev/null
expect 0 "a done step runs exactly once" test "$(runs)" -eq 1
expect 1 "a failing step reports failure" run_step bad failing_step "bad"
expect 1 "a failing step is not recorded" step_is_done bad
DRY_RUN=1
run_step dry count_step "dry" >/dev/null
expect 0 "dry run executes nothing" test "$(runs)" -eq 1
expect 1 "dry run records nothing" step_is_done dry
DRY_RUN=0

# SH-H2: a step's first failing command ends it and fails it, wherever
# run_step is called from. bash ignores errexit in a function run as part
# of a condition, so `if ! "$fn"` ran on past a failure and recorded the
# step as done.
midway_step() { false; touch "$TMP/after-false"; }
expect 1 "SH-H2: a step that fails midway reports failure" run_step midway midway_step "midway"
expect 1 "SH-H2: ... is not recorded as done" step_is_done midway
expect 1 "SH-H2: ... and stops at the failing command" test -e "$TMP/after-false"
called_in_if() { if run_step midway2 midway_step "midway2"; then return 0; else return 1; fi; }
expect 1 "SH-H2: so from inside an if too" called_in_if
ran_on_or_recorded() { [[ -e $TMP/after-false ]] || step_is_done midway2; }
expect 1 "SH-H2: ... not recorded, not run on" ran_on_or_recorded
pipe_step() { false | cat; touch "$TMP/after-pipe"; }
expect 1 "SH-H2: a failing pipeline fails the step" run_step pipe pipe_step "pipe"
expect 1 "SH-H2: ... and stops there" test -e "$TMP/after-pipe"
uses_installer_step() { [[ -n $INSTALLER_DIR && $DRY_RUN == 0 ]] && log_dim "x" >/dev/null && run true; }
expect 0 "SH-H2: a step still sees the installer's functions and variables" run_step uses uses_installer_step "uses"

# SH-H2: snapper's @snapshots. When the top-level mount fails, the step
# fails and fstab gets no line for /.snapshots (one for a subvolume that
# cannot be mounted stops the next boot in emergency mode). Stand-ins for
# sudo, findmnt, snapper, btrfs and mount; fstab writes land in a file.
stubs=$TMP/stubs
mkdir -p "$stubs"
cat >"$stubs/sudo" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
case "$1 $*" in
    "snapper "*list*) exit 1 ;;
    "mount "*subvolid=5*) [[ -n ${STUB_TOP_OK:-} ]] || exit 32 ;;
    "mount "*) [[ -n ${STUB_MOUNT_OK:-} ]] || exit 32 ;;
    "tee "*) cat >>"$STUB_FSTAB" ;;
esac
exit 0
S
cat >"$stubs/findmnt" <<'S'
#!/usr/bin/env bash
case "$*" in
    *FSROOT*/.snapshots*) echo "" ;;
    *FSROOT*) echo /@ ;;
    *SOURCE*) echo /dev/vda2 ;;
    *UUID*) echo 1234-abcd ;;
esac
S
printf '#!/bin/sh\nexit 1\n' >"$stubs/mountpoint"
chmod +x "$stubs"/*
snapper_step() {
    rm -f -- "$TMP/fstab" "$TMP/sudo.log"
    sed -i '/^snapper-config$/d' "$SIMURVAN_STATE_FILE" 2>/dev/null
    PATH="$stubs:$PATH" STUB_LOG="$TMP/sudo.log" STUB_FSTAB="$TMP/fstab" STUB_MOUNT_OK=${1:-} \
        STUB_TOP_OK=${2:-} run_step snapper-config step_snapper_config "snapper"
}
expect 1 "SH-H2: snapper: the top-level mount fails: the step fails" snapper_step
expect 1 "SH-H2: ... is not recorded as done" step_is_done snapper-config
expect 1 "SH-H2: ... and fstab gets no /.snapshots line" grep -qs '/.snapshots' "$TMP/fstab"
expect 1 "SH-H2: snapper: @snapshots made but it does not mount: the step fails" snapper_step "" 1
expect 1 "SH-H2: ... and fstab gets no /.snapshots line" grep -qs '/.snapshots' "$TMP/fstab"
expect 0 "SH-H2: snapper: everything works: the step is done" snapper_step 1 1
expect 0 "SH-H2: ... mounted by the line fstab gets" grep -qx 'mount -t btrfs -o rw,noatime,subvol=/@snapshots -- UUID=1234-abcd /.snapshots' "$TMP/sudo.log"
expect 0 "SH-H2: ... and fstab has it, once" test "$(grep -c '/.snapshots' "$TMP/fstab")" = 1
expect 0 "SH-H2: ... recorded as done" step_is_done snapper-config

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
