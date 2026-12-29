#!/usr/bin/env bash
# packaging/move-snapshot.sh on a copy of packaging/, against a file://
# archive with made-up databases. No root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
fails() { ! "$@"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# day DAY QT [LIMINE] [HYPRLAND] [LINUX]: an archive day whose extra.db
# carries qt6-base QT, limine LIMINE (12.11.1-1 by default; "none" for a
# day without it) and hyprland HYPRLAND (0.57.2-2 by default; "none"
# likewise), next to the hyprland-* packages that are not Hyprland; and
# whose core.db carries linux LINUX (7.3.6.arch1-1 by default; "none"
# likewise), next to the linux-* packages that are not the kernel; and
# plymouth PLYMOUTH (26.134.222-3) and greetd GREETD (0.10.3-2) in extra,
# next to plymouth-kcm and greetd-agreety ("none" likewise).
day() {
    local d=$work/archive/$1 t=$work/t lim=${3:-12.11.1-1} hy=${4:-0.57.2-2} lx=${5:-7.3.6.arch1-1}
    local pl=${6:-26.134.222-3} gd=${7:-0.10.3-2}
    for r in core extra; do
        rm -rf "$t" && mkdir -p "$t/$r-pkg-1-1" "$d/$r/os/x86_64"
        [[ $r == core ]] && mkdir -p "$t/linux-api-headers-7.0-1" "$t/linux-firmware-20261120-1" "$t/linux-headers-$lx"
        [[ $r == core && $lx != none ]] && mkdir -p "$t/linux-$lx"
        [[ $r == extra ]] && mkdir -p "$t/qt6-base-$2" "$t/hyprland-guiutils-0.2.2-7" "$t/hyprland-protocols-0.8.0-1"
        [[ $r == extra && $lim != none ]] && mkdir -p "$t/limine-$lim"
        [[ $r == extra && $hy != none ]] && mkdir -p "$t/hyprland-$hy"
        [[ $r == extra ]] && mkdir -p "$t/plymouth-kcm-6.8.3-1" "$t/greetd-agreety-0.10.3-2" "$t/greetd-tuigreet-0.11.2-1"
        [[ $r == extra && $pl != none ]] && mkdir -p "$t/plymouth-$pl"
        [[ $r == extra && $gd != none ]] && mkdir -p "$t/greetd-$gd"
        tar -czf "$d/$r/os/x86_64/$r.db" -C "$t" .
    done
}
fresh() {
    rm -rf "$work/p" && mkdir -p "$work/p"
    cp -a "$ROOT/packaging/." "$work/p/"
    sed -i 's|^SNAPSHOT=.*|SNAPSHOT=2026/11/28|' "$work/p/snapshot.conf"
    sed -i -e 's|^pkgver=.*|pkgver=2026.11.28|' -e 's|^pkgrel=.*|pkgrel=2|' "$work/p/simurvan-snapshot/PKGBUILD"
    sed -i 's|^pkgrel=.*|pkgrel=1.2|' "$work/p/quickshell/PKGBUILD"
    sed -i -e 's|^pkgver=.*|pkgver=0.57.2|' -e 's|^pkgrel=.*|pkgrel=2.1|' "$work/p/hyprland/PKGBUILD"
    sed -i -e 's|^_linux=.*|_linux=7.3.6.arch1-1|' -e 's|^pkgrel=.*|pkgrel=1|' "$work/p/nvidia-580xx/PKGBUILD"
    sed -i -e 's|^pkgver=.*|pkgver=26.134.222|' -e 's|^pkgrel=.*|pkgrel=3.1|' "$work/p/plymouth/PKGBUILD"
    sed -i -e 's|^pkgver=.*|pkgver=0.10.3|' -e 's|^pkgrel=.*|pkgrel=2.1|' "$work/p/greetd/PKGBUILD"
}
move() { MOVE_TODAY=20261130 MOVE_ARCHIVE_URL=file://$work/archive bash "$work/p/move-snapshot.sh" "$@"; }
day 2026/11/28 6.12.1-1
day 2026/11/29 6.12.1-1
day 2026/11/30 6.12.2-1 12.12.0-1
day 2026/11/26 6.12.1-1 none
day 2026/11/20 6.12.1-1
day 2026/12/01 6.12.1-1 12.11.1-1 0.57.2-3
day 2026/12/02 6.12.1-1 12.11.1-1 0.58.0-1
day 2026/12/03 6.12.1-1 12.11.1-1 none
day 2026/12/04 6.12.1-1 12.11.1-1 0.57.2-2 7.3.7.arch1-1
day 2026/12/05 6.12.1-1 12.11.1-1 0.57.2-2 7.3.6.arch1-2
day 2026/12/06 6.12.1-1 12.11.1-1 0.57.2-2 7.4.arch1-1
day 2026/12/07 6.12.1-1 12.11.1-1 0.57.2-2 none
day 2026/12/08 6.12.1-1 12.11.1-1 0.57.2-2 7.3.6.arch1-1 26.134.222-4 0.10.3-3
day 2026/12/09 6.12.1-1 12.11.1-1 0.57.2-2 7.3.6.arch1-1 26.200.1-1
day 2026/12/10 6.12.1-1 12.11.1-1 0.57.2-2 7.3.6.arch1-1 26.134.222-3 0.11.0-1
day 2026/12/11 6.12.1-1 12.11.1-1 0.57.2-2 7.3.6.arch1-1 none

fresh
check "moves to a newer day in the archive" move 2026/11/29
check "snapshot.conf has the day" grep -qx 'SNAPSHOT=2026/11/29' "$work/p/snapshot.conf"
check "snapshot.conf has the day's limine" grep -qx 'LIMINE=12.11.1-1' "$work/p/snapshot.conf"
check "simurvan-snapshot is the day, pkgrel 1" bash -c "grep -qx 'pkgver=2026.11.29' '$work/p/simurvan-snapshot/PKGBUILD' && grep -qx 'pkgrel=1' '$work/p/simurvan-snapshot/PKGBUILD'"
check "same Qt: quickshell unchanged" grep -qx 'pkgrel=1.2' "$work/p/quickshell/PKGBUILD"
check "same Hyprland build: hyprland unchanged" grep -qx 'pkgrel=2.1' "$work/p/hyprland/PKGBUILD"
check "same Plymouth and greetd builds: unchanged" bash -c "grep -qx 'pkgrel=3.1' '$work/p/plymouth/PKGBUILD' && grep -qx 'pkgrel=2.1' '$work/p/greetd/PKGBUILD'"
check "same linux: nvidia-580xx unchanged" bash -c "grep -qx '_linux=7.3.6.arch1-1' '$work/p/nvidia-580xx/PKGBUILD' && grep -qx 'pkgrel=1' '$work/p/nvidia-580xx/PKGBUILD'"
check "the rest of snapshot.conf is untouched" bash -c "diff <(grep -Ev '^(SNAPSHOT|LIMINE)=' '$ROOT/packaging/snapshot.conf') <(grep -Ev '^(SNAPSHOT|LIMINE)=' '$work/p/snapshot.conf')"

fresh
check "a day with another Qt" move 2026/11/30
check "raises quickshell's pkgrel" grep -qx 'pkgrel=1.3' "$work/p/quickshell/PKGBUILD"
check "a day with another limine writes it" grep -qx 'LIMINE=12.12.0-1' "$work/p/snapshot.conf"

fresh
check "the same day is refused" fails move 2026/11/28
check "an older day is refused" fails move 2026/11/27
check "a day not in the archive is refused" fails move 2026/11/25
check "a future day is refused" fails move 2999/01/01
check "not a day" fails move 2026-11-29
check "nothing was written by the refusals" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

fresh
sed -i 's|^SNAPSHOT=.*|SNAPSHOT=2026/11/20|' "$work/p/snapshot.conf"
check "a day without limine is refused" fails move 2026/11/26
check "nothing was written for it" grep -qx 'SNAPSHOT=2026/11/20' "$work/p/snapshot.conf"

# Simurvan's Hyprland (ADR 0038) follows Arch's rebuilds and stops at a new
# Hyprland.
move_to() { MOVE_TODAY=20261231 MOVE_ARCHIVE_URL=file://$work/archive bash "$work/p/move-snapshot.sh" "$@"; }
fresh
check "Arch rebuilt Hyprland: the move goes on" move_to 2026/12/01
check "and follows Arch's pkgrel (2.1 -> 3.1)" grep -qx 'pkgrel=3.1' "$work/p/hyprland/PKGBUILD"
check "the pkgver stays" grep -qx 'pkgver=0.57.2' "$work/p/hyprland/PKGBUILD"

fresh
check "a new Hyprland stops the move" fails move_to 2026/12/02
check "it says what to do" bash -c "MOVE_TODAY=20261231 MOVE_ARCHIVE_URL=file://$work/archive bash '$work/p/move-snapshot.sh' 2026/12/02 2>&1 | grep -q 'move packaging/hyprland to it first'"
check "and nothing was written" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"
check "hyprland untouched" grep -qx 'pkgrel=2.1' "$work/p/hyprland/PKGBUILD"

fresh
check "a day without hyprland is refused" fails move_to 2026/12/03
check "nothing was written for it" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

fresh
sed -i 's|^pkgrel=.*|pkgrel=2|' "$work/p/hyprland/PKGBUILD"
check "a hyprland pkgrel without Simurvan's number is refused" fails move_to 2026/12/01

# NVIDIA's 580 modules (ADR 0042 H2b) follow a new linux of their series
# and stop the move at a new series.
fresh
check "a new linux of the same series: the move goes on" move_to 2026/12/04
check "and nvidia-580xx is built for it" grep -qx '_linux=7.3.7.arch1-1' "$work/p/nvidia-580xx/PKGBUILD"
check "with the next pkgrel (1 -> 2)" grep -qx 'pkgrel=2' "$work/p/nvidia-580xx/PKGBUILD"
check "its pkgver stays" grep -qx 'pkgver=580.196.07' "$work/p/nvidia-580xx/PKGBUILD"
check "the user space is untouched" diff -q "$ROOT/packaging/nvidia-580xx-utils/PKGBUILD" "$work/p/nvidia-580xx-utils/PKGBUILD"

fresh
check "Arch rebuilt linux: followed too" move_to 2026/12/05
check "nvidia-580xx is built for the rebuild" bash -c "grep -qx '_linux=7.3.6.arch1-2' '$work/p/nvidia-580xx/PKGBUILD' && grep -qx 'pkgrel=2' '$work/p/nvidia-580xx/PKGBUILD'"

fresh
check "a new linux series stops the move" fails move_to 2026/12/06
check "it says what to do" bash -c "MOVE_TODAY=20261231 MOVE_ARCHIVE_URL=file://$work/archive bash '$work/p/move-snapshot.sh' 2026/12/06 2>&1 | grep -q 'check NVIDIA.s 580 modules against Linux 7.4 first'"
check "and nothing was written" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"
check "nvidia-580xx untouched" bash -c "grep -qx '_linux=7.3.6.arch1-1' '$work/p/nvidia-580xx/PKGBUILD' && grep -qx 'pkgrel=1' '$work/p/nvidia-580xx/PKGBUILD'"

fresh
check "a day without linux is refused" fails move_to 2026/12/07
check "nothing was written for it" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

# Simurvan's Plymouth and greetd (ADR 0049) follow Arch's rebuilds and stop
# at a new version, as Hyprland does.
fresh
check "Arch rebuilt Plymouth and greetd: the move goes on" move_to 2026/12/08
check "plymouth follows Arch's pkgrel (3.1 -> 4.1)" grep -qx 'pkgrel=4.1' "$work/p/plymouth/PKGBUILD"
check "greetd follows Arch's pkgrel (2.1 -> 3.1)" grep -qx 'pkgrel=3.1' "$work/p/greetd/PKGBUILD"
check "their pkgvers stay" bash -c "grep -qx 'pkgver=26.134.222' '$work/p/plymouth/PKGBUILD' && grep -qx 'pkgver=0.10.3' '$work/p/greetd/PKGBUILD'"

fresh
check "a new Plymouth stops the move" fails move_to 2026/12/09
check "it says what to do" bash -c "MOVE_TODAY=20261231 MOVE_ARCHIVE_URL=file://$work/archive bash '$work/p/move-snapshot.sh' 2026/12/09 2>&1 | grep -q 'move packaging/plymouth to it first'"
check "and nothing was written" bash -c "grep -qx 'SNAPSHOT=2026/11/28' '$work/p/snapshot.conf' && grep -qx 'pkgrel=3.1' '$work/p/plymouth/PKGBUILD'"

fresh
check "a new greetd stops the move" fails move_to 2026/12/10
check "it names greetd" bash -c "MOVE_TODAY=20261231 MOVE_ARCHIVE_URL=file://$work/archive bash '$work/p/move-snapshot.sh' 2026/12/10 2>&1 | grep -q 'move packaging/greetd to it first'"
check "and nothing was written" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

fresh
check "a day without plymouth is refused" fails move_to 2026/12/11
check "nothing was written for it" grep -qx 'SNAPSHOT=2026/11/28' "$work/p/snapshot.conf"

fresh
sed -i 's|^pkgrel=.*|pkgrel=2|' "$work/p/greetd/PKGBUILD"
check "a greetd pkgrel without Simurvan's number is refused" fails move_to 2026/12/01

# Malformed archive versions must be rejected before anything is written.
day 2026/12/12 6.12.2-1 '12.12.0&-1'
day 2026/12/13 6.12.2-1 12.12.0-1 0.57.2-2 '7.3.7.arch1|-1'
reject_version() {
    local out
    if out=$(move_to "$1" 2>&1); then
        printf 'unexpected successful move: %s\n' "$out"
        return 1
    fi
    grep -Fq -- "invalid $2 version" <<<"$out" && diff -qr "$work/before" "$work/p"
}
fresh
cp -a "$work/p" "$work/before"
check "invalid limine version leaves packaging untouched" reject_version 2026/12/12 limine
check "invalid linux version leaves packaging untouched" reject_version 2026/12/13 linux

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
