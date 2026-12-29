#!/usr/bin/env bash
# Move the Arch snapshot to a new day (ADR 0012, docs/RELEASING.md): the
# x86_64 part, which needs no root. The aarch64 lock for the same day is
# written after it by `packaging/aarch64-snapshot.sh lock` (pacman, root):
# .github/workflows/move-snapshot.yml runs both.
#
#   packaging/move-snapshot.sh [YYYY/MM/DD]     (default: yesterday, UTC)
#
# - the day only moves forward (ADR 0013) and must be in the archive (its
#   core and extra databases answer);
# - SNAPSHOT in packaging/snapshot.conf, and pkgver (the day with dots)
#   with pkgrel=1 in packaging/simurvan-snapshot/PKGBUILD;
# - LIMINE in snapshot.conf: the new day's limine package version (the
#   pull request's Limine probe then proves its behaviour, ADR 0021);
# - when the new day's qt6-base differs from the old day's, quickshell's
#   pkgrel goes up by 0.1 (ADR 0015: it is built against one exact Qt).
# - Simurvan's Hyprland (ADR 0038) follows the new day's Arch hyprland: the
#   same pkgver and a new Arch pkgrel (a rebuild, often for a library's new
#   soname) gives pkgrel=<Arch's>.1; another pkgver stops the move, since the
#   patch must be checked against the new source by hand
#   (packaging/hyprland, tests/hyprland_patch_test.sh).
# - Simurvan's Plymouth and greetd (ADR 0049) follow Arch's the same way
#   (packaging/plymouth, packaging/greetd, tests/handoff_patches_test.sh).
# - NVIDIA's 580 legacy modules (ADR 0042 H2b) are built for one exact
#   linux (packaging/nvidia-580xx, _linux): a new linux of the same series
#   (7.3.6 -> 7.3.7, or Arch's rebuild 7.3.6.arch1-2) is written there with
#   the next pkgrel; a new series (7.3 -> 7.4) stops the move, since
#   NVIDIA's code must be checked against it first (the AUR's 580.196.07
#   needs a patch for 7.4).
#
# Prints what it changed. ARCHIVE_URL from snapshot.conf, or MOVE_ARCHIVE_URL
# (and MOVE_TODAY, YYYYMMDD) for tests (tests/move_snapshot_test.sh).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONF=$HERE/snapshot.conf
SNAP_PKGBUILD=$HERE/simurvan-snapshot/PKGBUILD
QS_PKGBUILD=$HERE/quickshell/PKGBUILD
HY_PKGBUILD=$HERE/hyprland/PKGBUILD
PL_PKGBUILD=$HERE/plymouth/PKGBUILD
GD_PKGBUILD=$HERE/greetd/PKGBUILD
NV_PKGBUILD=$HERE/nvidia-580xx/PKGBUILD
die() { printf 'move-snapshot: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

# shellcheck source=snapshot.conf
source "$CONF"
ARCHIVE=${MOVE_ARCHIVE_URL:-$ARCHIVE_URL}
old=$SNAPSHOT
new=${1:-$(date -u -d yesterday +%Y/%m/%d)}
if ! [[ $new =~ ^[0-9]{4}/[0-9]{2}/[0-9]{2}$ ]] || ! date -u -d "${new//\//-}" >/dev/null 2>&1; then
    die "not a day: $new (YYYY/MM/DD)"
fi
[[ ${new//\//} > ${old//\//} ]] || die "the day only moves forward: $old is current, $new is not after it"
[[ ${new//\//} -le ${MOVE_TODAY:-$(date -u +%Y%m%d)} ]] || die "$new is in the future"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for r in core extra; do
    curl -fsSL --retry 3 -o "$work/$r.db" "$ARCHIVE/$new/$r/os/x86_64/$r.db" || die "$new is not in the archive ($r.db)"
done
curl -fsSL --retry 3 -o "$work/old-extra.db" "$ARCHIVE/$old/extra/os/x86_64/extra.db" || die "cannot read the current day's extra.db ($old)"
qt() { tar -tzf "$1" | sed -n 's|^\(\./\)\{0,1\}qt6-base-\([^/]*-[^/-]*\)/$|\2|p' | head -n1; }
lim=$(tar -tzf "$work/extra.db" | sed -n 's|^\(\./\)\{0,1\}limine-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
[[ -n $lim ]] || die "limine not found in $new's extra.db"
# These pins become both sed replacement text and shell assignments.
# Match the Limine format required by simurvan-snapshot/PKGBUILD.
[[ $lim =~ ^[0-9][0-9.]*-[0-9]+$ ]] || die "invalid limine version in $new's extra.db"
qt_old=$(qt "$work/old-extra.db")
qt_new=$(qt "$work/extra.db")
[[ -n $qt_old && -n $qt_new ]] || die "qt6-base not found in extra.db"
# Hyprland: decided before anything is written, so a stop leaves no half move.
hy_arch=$(tar -tzf "$work/extra.db" | sed -n 's|^\(\./\)\{0,1\}hyprland-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
[[ -n $hy_arch ]] || die "hyprland not found in $new's extra.db"
hy_ver=$(sed -n 's/^pkgver=//p' "$HY_PKGBUILD")
hy_rel=$(sed -n 's/^pkgrel=//p' "$HY_PKGBUILD")
[[ $hy_rel =~ ^([0-9]+)\.([0-9]+)$ ]] || die "hyprland pkgrel is not <Arch's>.<Simurvan's>: $hy_rel"
hy_base=${BASH_REMATCH[1]}
[[ ${hy_arch%-*} == "$hy_ver" ]] ||
    die "$new has Hyprland $hy_arch and Simurvan builds $hy_ver: move packaging/hyprland to it first (source, checksum, the patch checked by tests/hyprland_patch_test.sh; ADR 0038)"
hy_arch_rel=${hy_arch##*-}
[[ $hy_arch_rel =~ ^[0-9]+$ ]] || die "Arch's hyprland pkgrel is not a number: $hy_arch"
# Plymouth and greetd (ADR 0049): the same rule, decided here too. follow
# NAME PKGBUILD TEST sets to[NAME] to Arch's pkgrel when Arch rebuilt the
# same version, empty when nothing changes; any other version stops.
declare -A to=() seen=() pkgbuild_of=([plymouth]=$PL_PKGBUILD [greetd]=$GD_PKGBUILD)
follow() {
    local name=$1 pkgbuild=$2 test=$3 arch ver rel base
    arch=$(tar -tzf "$work/extra.db" | sed -n "s|^\(\./\)\{0,1\}$name-\([0-9][^/]*-[^/-]*\)/\$|\2|p" | head -n1)
    [[ -n $arch ]] || die "$name not found in $new's extra.db"
    ver=$(sed -n 's/^pkgver=//p' "$pkgbuild")
    rel=$(sed -n 's/^pkgrel=//p' "$pkgbuild")
    [[ $rel =~ ^([0-9]+)\.([0-9]+)$ ]] || die "$name pkgrel is not <Arch's>.<Simurvan's>: $rel"
    base=${BASH_REMATCH[1]}
    [[ ${arch%-*} == "$ver" ]] ||
        die "$new has $name $arch and Simurvan builds $ver: move packaging/$name to it first (source, checksums, the patch checked by $test; ADR 0049)"
    [[ ${arch##*-} =~ ^[0-9]+$ ]] || die "Arch's $name pkgrel is not a number: $arch"
    to[$name]=''
    if [[ ${arch##*-} != "$base" ]]; then
        to[$name]=${arch##*-}
    fi
    seen[$name]="$arch, Simurvan's $ver-$rel"
}
for name in plymouth greetd; do
    follow "$name" "${pkgbuild_of[$name]}" tests/handoff_patches_test.sh
done
# The kernel NVIDIA's 580 modules are built for: decided before anything is
# written too. A series is the version up to its second dot (7.3 of 7.3.6,
# 7.4 of 7.4.arch1).
series() { [[ $1 =~ ^([0-9]+\.[0-9]+)[.] ]] && printf '%s' "${BASH_REMATCH[1]}"; }
lx_new=$(tar -tzf "$work/core.db" | sed -n 's|^\(\./\)\{0,1\}linux-\([0-9][^/]*-[^/-]*\)/$|\2|p' | head -n1)
[[ -n $lx_new ]] || die "linux not found in $new's core.db"
# Match the Arch kernel version format used by bump-hardware-kernel.sh.
[[ $lx_new =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?\.arch[0-9]+-[0-9]+$ ]] || die "invalid linux version in $new's core.db"
lx_old=$(sed -n 's/^_linux=//p' "$NV_PKGBUILD")
nv_rel=$(sed -n 's/^pkgrel=//p' "$NV_PKGBUILD")
[[ -n $lx_old ]] || die "no _linux= in $NV_PKGBUILD"
[[ $nv_rel =~ ^[0-9]+$ ]] || die "nvidia-580xx pkgrel is not a number: $nv_rel"
s_old=$(series "$lx_old") || die "not a linux version: _linux=$lx_old"
s_new=$(series "$lx_new") || die "not a linux version: $lx_new in $new's core.db"
[[ $s_old == "$s_new" ]] ||
    die "$new has linux $lx_new, a new series after $lx_old: check NVIDIA's 580 modules against Linux $s_new first (packaging/nvidia-580xx: build it on that kernel, then set _linux; ADR 0042 H2b)"

sed -i -e "s|^SNAPSHOT=.*|SNAPSHOT=$new|" -e "s|^LIMINE=.*|LIMINE=$lim|" "$CONF"
sed -i -e "s|^pkgver=.*|pkgver=${new//\//.}|" -e "s|^pkgrel=.*|pkgrel=1|" "$SNAP_PKGBUILD"
for want in "$CONF:SNAPSHOT=$new" "$CONF:LIMINE=$lim" "$SNAP_PKGBUILD:pkgver=${new//\//.}" "$SNAP_PKGBUILD:pkgrel=1"; do
    grep -Fqx -- "${want#*:}" "${want%%:*}" || die "could not write the new day (${want#*:})"
done
say "snapshot: $old -> $new (simurvan-snapshot ${new//\//.}-1)"
if [[ $lim != "${LIMINE:-}" ]]; then
    say "limine: ${LIMINE:-none} -> $lim (the Limine probe must pass on it)"
else
    say "limine: $lim on both days"
fi

if [[ $qt_old != "$qt_new" ]]; then
    rel=$(sed -n 's/^pkgrel=//p' "$QS_PKGBUILD")
    [[ $rel =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "quickshell pkgrel is not a number: $rel"
    next=$(awk -v r="$rel" 'BEGIN { printf "%.1f", r + 0.1 }')
    sed -i "s|^pkgrel=.*|pkgrel=$next|" "$QS_PKGBUILD"
    grep -qx "pkgrel=$next" "$QS_PKGBUILD" || die "could not raise quickshell's pkgrel"
    say "qt6-base: $qt_old -> $qt_new; quickshell pkgrel $rel -> $next"
else
    say "qt6-base: $qt_new on both days; quickshell unchanged"
fi

if [[ $hy_arch_rel != "$hy_base" ]]; then
    sed -i "s|^pkgrel=.*|pkgrel=$hy_arch_rel.1|" "$HY_PKGBUILD"
    grep -qx "pkgrel=$hy_arch_rel.1" "$HY_PKGBUILD" || die "could not follow Arch's hyprland pkgrel"
    say "hyprland: Arch rebuilt it ($hy_ver-$hy_base -> $hy_arch); Simurvan's pkgrel $hy_rel -> $hy_arch_rel.1"
else
    say "hyprland: $hy_arch, as Simurvan's $hy_ver-$hy_rel is built on; unchanged"
fi

for name in plymouth greetd; do
    if [[ -n ${to[$name]} ]]; then
        sed -i "s|^pkgrel=.*|pkgrel=${to[$name]}.1|" "${pkgbuild_of[$name]}"
        grep -qx "pkgrel=${to[$name]}.1" "${pkgbuild_of[$name]}" || die "could not follow Arch's $name pkgrel"
        say "$name: Arch rebuilt it ($name ${seen[$name]}); Simurvan's pkgrel -> ${to[$name]}.1"
    else
        say "$name: ${seen[$name]}, as it is built on; unchanged"
    fi
done

if [[ $lx_new != "$lx_old" ]]; then
    nv_next=$((nv_rel + 1))
    sed -i -e "s|^_linux=.*|_linux=$lx_new|" -e "s|^pkgrel=.*|pkgrel=$nv_next|" "$NV_PKGBUILD"
    for want in "_linux=$lx_new" "pkgrel=$nv_next"; do
        grep -Fqx -- "$want" "$NV_PKGBUILD" || die "could not move nvidia-580xx to linux $lx_new ($want)"
    done
    say "linux: $lx_old -> $lx_new; nvidia-580xx pkgrel $nv_rel -> $nv_next (to be built for it)"
else
    say "linux: $lx_new, as nvidia-580xx is built for; unchanged"
fi
