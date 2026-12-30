#!/usr/bin/env bash
# simurvan:lane root
# ADR 0175: an ISO kept as a file (Ventoy, every multiboot stick) is found
# again after archiso's copytoram let its loop device go. On hardware
# (release ISO v0.1.0-alpha.1, a Ventoy stick) the initramfs recorded
# /dev/loop0, archiso's `umount -d /run/archiso/bootmnt` detached it, and
# the installer said the medium was not there.
#
# 1. The ADR: proposed, indexed, in the changelog; it records what was
#    seen on hardware, archiso's `umount -d`, and why the release ISO took
#    archiso's own handler (no airootfs.layer on it).
# 2. The record (hooks/simurvan-medium), run in dash and busybox ash
#    against stand-ins for lsblk, blkid, blockdev, mount and losetup: an
#    ISO file found on a stick is recorded as its loop device, its number
#    and the file's path under /run/simurvan/host; a medium that is a
#    device of its own leaves the third line empty. Written under SM_ROOT,
#    never to this machine's /run.
# 3. The wiring: the live system reads the file under the same
#    /run/simurvan/host, attaches it read-only and proves its UUID
#    (crates/simurvan-install-core/src/medium.rs, whose unit tests show
#    it); CI runs this test as root.
#
# HOOK=path runs 2 against another copy of the hook (the proof runs main's
# to show it fails there). Writes only to a temporary directory.
# shellcheck disable=SC2016  # $ in the stand-ins' single-quoted scripts is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0175-*.md" 2>/dev/null | sort | head -1)
HOOK=${HOOK:-$ROOT/iso/profile/airootfs/etc/initcpio/hooks/simurvan-medium}
MEDIUM=$ROOT/crates/simurvan-install-core/src/medium.rs
PASS=0 FAIL=0 SKIP=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# 1. The ADR.
ok "the ADR exists" test -n "$A"
if [[ -n $A ]]; then
    ok "it is proposed" grep -q '^- Status: proposed' "$A"
    ok "it records what was seen on hardware" bash -c "grep -q 'v0.1.0-alpha.1' '$A' && grep -q 'can.t read superblock' '$A'"
    ok "it names archiso's umount -d" grep -qF 'umount -d /run/archiso/bootmnt' "$A"
    ok "it says why archiso's own handler ran (no airootfs.layer)" bash -c "grep -q 'airootfs.layer' '$A' && grep -q '49524782699' '$A'"
    ok "it weighs keeping the loop instead" grep -qi 'second loop' "$A"
    ok "it keeps ADR 0092's read-only guarantee" grep -q '0092' "$A"
    ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
    ok "the changelog has it under Unreleased" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.1\.0-alpha\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0175'"
fi

# 2. The record, against stand-ins (as tests/adr_0092_test.sh): each
# device is a node under $D made with mknod, so [ -b ] holds; nothing
# opens it, every program that would is a stand-in.
UUID=2026-12-15-10-02-52-00
run_search() { # run_search SHELL
    "$1" -c '
        S=$1 D=$2 SM_ROOT=$3 HOOK=$4 UUID=$5
        archisosearchuuid=$UUID archisosearchfilename=/boot/$UUID.uuid archisodevice=
        log() { printf "%s\n" "$*" >>"$S/calls"; }
        name() { printf "%s" "${1##*/}"; }
        msg() { :; }
        getarg() { [ "$1" = simurvan.medium_wait ] && { echo 0; return; }; echo "$2"; }
        sleep() { :; }
        modprobe() { :; }
        launch_interactive_shell() { log SHELL; }
        lsblk() {
            case "$*" in
                *"RM == 1"*) for f in "$S"/*.rm; do [ "$(cat "$f")" = 1 ] && printf "%s\n" "$D/$(basename "$f" .rm)"; done ;;
                -ndo\ RM\ *) cat "$S/$(name "$3").rm" ;;
                -ndo\ MAJ:MIN\ *) echo "7:99" ;;
                *) : ;;
            esac
        }
        blkid() {
            case "$*" in
                "-lt UUID=$UUID -o device") [ -e "$S/by-uuid" ] && cat "$S/by-uuid" ;;
                "-o value -s TYPE "*) cat "$S/$(name "$5").type" 2>/dev/null ;;
                "-p -o value -s UUID "*) case "$6" in *.iso) echo "$UUID" ;; esac ;;
                *) return 2 ;;
            esac
        }
        blockdev() {
            n=$(name "$2")
            case "$1" in
                --getro) cat "$S/$n.ro" ;;
                --setro) echo 1 >"$S/$n.ro" ;;
                --setrw) echo 0 >"$S/$n.ro" ;;
            esac
        }
        mountpoint() { [ -e "$S/mounted" ]; }
        mount() {
            : >"$S/mounted"
            mkdir -p "$SM_ROOT/run/simurvan/host/ISO"
            : >"$SM_ROOT/run/simurvan/host/ISO/simurvan-2026.12.15-x86_64.iso"
        }
        umount() { log "umount $*"; rm -f "$S/mounted"; rm -rf "$SM_ROOT/run/simurvan/host"/*; }
        losetup() { log "losetup $*"; echo /dev/loop0; }
        . "$HOOK"
        _sm_log() { :; }
        simurvan_live_mount_handler() { log "LIVE $archisodevice"; }
        simurvan_medium_mount_handler /new_root
        :' _ "$S" "$D" "$tmp/root" "$HOOK" "$UUID"
}
fresh() {
    rm -rf -- "$tmp/s" "$tmp/d" "$tmp/root"
    S=$tmp/s D=$tmp/d
    mkdir -p "$S" "$D" "$tmp/root"
}
record() { cat "$tmp/root/run/simurvan/medium-device" 2>/dev/null; }
shells=(dash)
command -v busybox >/dev/null && shells+=("busybox ash")
if ((EUID != 0)); then
    skip "the record against stand-ins: not root (its devices are made with mknod)"
    shells=()
fi
for sh in "${shells[@]}"; do
    read -r -a shc <<<"$sh"
    if ! command -v "${shc[0]}" >/dev/null; then
        skip "the record in $sh: not installed"
        continue
    fi
    if [[ ${#shc[@]} -gt 1 ]]; then
        printf '#!/bin/sh\nexec %s "$@"\n' "$sh" >"$tmp/shwrap"
        chmod +x "$tmp/shwrap"
        run=$tmp/shwrap
    else
        run=${shc[0]}
    fi
    # A: the ISO as a file on a Ventoy stick's exFAT partition.
    fresh
    mknod "$D/sda1" b 7 201
    printf 'exfat\n' >"$S/sda1.type"; printf '1\n' >"$S/sda1.rm"; printf '0\n' >"$S/sda1.ro"
    run_search "$run" >/dev/null 2>&1
    ok "[$sh] the ISO file is found and attached as a loop device" grep -qx 'LIVE /dev/loop0' "$S/calls"
    ok "[$sh] the record names the loop, its number and the file under /run/simurvan/host" \
        test "$(record)" = "$(printf '/dev/loop0\n7:99\nISO/simurvan-2026.12.15-x86_64.iso')"
    ok "[$sh] three lines, each ended" test "$(record | wc -l)" = 3
    ok "[$sh] the file is there under the host mount the record is relative to" \
        test -f "$tmp/root/run/simurvan/host/$(record | sed -n 3p)"
    no "[$sh] the stick stays mounted" grep -q '^umount' "$S/calls"
    # B: the medium is a device of its own (dd, Etcher; Ventoy's mapper).
    fresh
    mknod "$D/sdb" b 8 16
    printf '%s\n' "$D/sdb" >"$S/by-uuid"
    run_search "$run" >/dev/null 2>&1
    ok "[$sh] a device found by its UUID is the medium" grep -qx "LIVE $D/sdb" "$S/calls"
    ok "[$sh] its record leaves the file empty" test "$(record)" = "$(printf '%s\n7:99\n' "$D/sdb")"
    ok "[$sh] still three lines" test "$(record | wc -l)" = 3
    no "[$sh] nothing attached" grep -q '^losetup' "$S/calls"
done
ok "the hook parses in dash" dash -n "$HOOK"

# 3. The wiring.
ok "the live system reads the file under the hook's host mount" bash -c \
    'grep -qF "_sm_host=\"\${SM_ROOT:-}/run/simurvan/host\"" "$1" && grep -qF "pub const HOST_MOUNT: &str = \"/run/simurvan/host\";" "$2"' _ "$HOOK" "$MEDIUM"
ok "and attaches it read-only, as the initramfs did" bash -c \
    'grep -qF "losetup -r -f --show \"\$f\"" "$1" && grep -qF ".output(\"losetup\", &[\"-r\", \"-f\", \"--show\", &path])" "$2"' _ "$HOOK" "$MEDIUM"
ok "and proves its UUID as the initramfs did" bash -c \
    'grep -qF "blkid -p -o value -s UUID \"\$f\"" "$1" && grep -qF ".output(\"blkid\", &[\"-p\", \"-o\", \"value\", \"-s\", \"UUID\", dev])" "$2"' _ "$HOOK" "$MEDIUM"
ok "its unit tests are there" bash -c 'grep -q "fn an_iso_files_loop_let_go_by_copytoram_is_attached_again_and_proved" "$1" && grep -q "fn an_iso_file_with_another_uuid_is_let_go_and_no_medium" "$1"' _ "$MEDIUM"
ok "CI runs this test as root (a root file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/adr_0175_test.sh) == *root* ]]' _ "$ROOT"

printf '%s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
