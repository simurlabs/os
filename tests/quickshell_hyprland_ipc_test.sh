#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks
# ADR 0364: Simurvan's Quickshell carries a fix for the Hyprland IPC crash
# ("pure virtual method called", or a segfault, below
# HyprlandToplevel::updateFromObject or HyprlandMonitor::updateFromObject;
# upstream Quickshell issues #1110 and #1145, open). Qt keeps a pointer to
# each changed property's first observer through a property update group
# and calls it at the group's end, even when a QML binding replaced in the
# group destroyed it; the bar binds Hyprland toplevels, so it is hit. The
# patch sets those properties one by one, outside any group.
#
# Checked here: the patch is the one the PKGBUILD carries (sources, sum,
# prepare(), a new pkgrel); it touches the two Hyprland IPC objects only
# and only takes the groups out; and on the tag the package builds
# (v0.3.2, 4f508be) every patch prepare() applies goes in with no fuzz,
# after which no property update group is left where a reply or an event
# sets a toplevel's or a monitor's properties (the crash's frames).
#
# The tag is read from QUICKSHELL_SRC (a checkout of it) when set, else
# cloned. Without the network the tag half is skipped, except under CI,
# where a skip would hide it, so it fails.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR=$ROOT/packaging/quickshell
NAME=hyprland-ipc-no-update-groups.patch
PATCH=$DIR/$NAME
PKGBUILD=$DIR/PKGBUILD
TAG=v0.3.2
COMMIT=4f508be500dea6e5732cc3d50382a0048b17e7b1
IPC=src/wayland/hyprland/ipc
PASS=0
FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# The patch the package carries.
check "packaging/quickshell carries $NAME" test -s "$PATCH"
files=$(grep -E '^diff --git ' "$PATCH" 2>/dev/null | awk '{ sub(/^b\//, "", $4); print $4 }' | sort | tr '\n' ' ')
check "the patch touches the Hyprland IPC toplevel and monitor only" \
    test "$files" = "$IPC/hyprland_toplevel.cpp $IPC/monitor.cpp "
check "... takes out four property update groups (begin and end)" \
    bash -c 'test "$(grep -cE "^-\s*Qt::beginPropertyUpdateGroup\(\);" "$1")" -eq 4 && test "$(grep -cE "^-\s*Qt::endPropertyUpdateGroup\(\);" "$1")" -eq 4' _ "$PATCH"
check "... and starts none" bash -c '! grep -qE "^\+.*PropertyUpdateGroup\(" "$1"' _ "$PATCH"
check "... names the upstream issues it fixes (#1110, #1145)" \
    bash -c 'grep -q "quickshell#1110" "$1" && grep -q "#1145" "$1"' _ "$PATCH"
sum=$(sha256sum "$PATCH" 2>/dev/null | cut -d' ' -f1)
check "the PKGBUILD carries this patch, by its sum" grep -q "'${sum:-none}'" "$PKGBUILD"
check "... in its sources" grep -qE "^ +${NAME//./\\.}\)?$" "$PKGBUILD"
check "... applied in prepare() with no fuzz" \
    grep -qxF "	patch -Np1 --fuzz=0 --no-backup-if-mismatch -i ../$NAME" "$PKGBUILD"
check "... with a new pkgrel (another build of 0.3.2)" grep -qx 'pkgrel=1.4' "$PKGBUILD"
check "... still the tag $TAG" bash -c 'grep -qx "pkgver=0.3.2" "$1" && grep -qF "#tag=v\$pkgver" "$1"' _ "$PKGBUILD"
check "the shell binds Hyprland toplevels (why the crash reaches it)" \
    grep -rqE '\.toplevels\b' "$ROOT/shell"

# The tag the package builds.
src=$work/quickshell
got=
if [[ -n ${QUICKSHELL_SRC:-} ]]; then
    cp -a "$QUICKSHELL_SRC" "$src" && got=1
else
    for url in https://github.com/quickshell-mirror/quickshell.git https://git.outfoxxed.me/quickshell/quickshell.git; do
        if timeout 120 git clone -q --depth 1 --branch "$TAG" "$url" "$src" 2>/dev/null; then got=1 && break; fi
        rm -rf -- "$src"
    done
fi
if [[ -z $got ]]; then
    if [[ -n ${CI:-} ]]; then
        FAIL=$((FAIL + 1))
        printf 'FAIL the tag %s could not be fetched\n' "$TAG"
    else
        printf 'SKIP the tag half: %s could not be fetched (offline?)\n' "$TAG"
    fi
else
    check "the tag is $COMMIT" test "$(git -C "$src" rev-parse HEAD 2>/dev/null)" = "$COMMIT"
    check "on the tag, the Hyprland IPC toplevel and monitor update in groups (the crash)" \
        bash -c 'grep -q "Qt::beginPropertyUpdateGroup" "$1/hyprland_toplevel.cpp" && grep -q "Qt::beginPropertyUpdateGroup" "$1/monitor.cpp"' _ "$src/$IPC"
    # Every patch prepare() applies, in its order, as it applies them.
    mapfile -t patches < <(sed -n '/^prepare() {/,/^}/p' "$PKGBUILD" | sed -n 's|.*patch -Np1.* -i \.\./\([^ ]*\)$|\1|p')
    check "prepare() applies this patch" bash -c 'printf "%s\n" "${@:2}" | grep -qxF "$1"' _ "$NAME" "${patches[@]}"
    applied=1
    for p in "${patches[@]}"; do
        if ! (cd "$src" && patch -Np1 --fuzz=0 --no-backup-if-mismatch -i "$DIR/$p") >"$work/patch.log" 2>&1; then
            applied=
            FAIL=$((FAIL + 1))
            printf 'FAIL %s applies to %s with no fuzz\n' "$p" "$TAG"
            sed 's/^/    | /' "$work/patch.log"
        fi
    done
    [[ -n $applied ]] && PASS=$((PASS + 1))
    for f in HyprlandToplevel::updateInitial@hyprland_toplevel.cpp HyprlandToplevel::updateFromObject@hyprland_toplevel.cpp \
        HyprlandMonitor::updateFromObject@monitor.cpp HyprlandMonitor::setActiveWorkspace@monitor.cpp; do
        check "patched, ${f%@*} sets its properties outside any update group" \
            bash -c 'body=$(awk -v fn="$2" "index(\$0, \"void \" fn \"(\") == 1 { on = 1 } on { print } on && /^}/ { exit }" "$1") && [[ -n $body ]] && ! grep -q PropertyUpdateGroup <<<"$body"' _ "$src/$IPC/${f#*@}" "${f%@*}"
    done
    check "... the toplevel and the monitor still take each reply" \
        bash -c 'grep -q "this->bLastIpcObject = object;" "$1/hyprland_toplevel.cpp" && grep -q "this->bActiveWorkspace = workspace;" "$1/monitor.cpp"' _ "$src/$IPC"
    check "... and nothing else patched has a reject" bash -c '! find "$1" -name "*.rej" | grep -q .' _ "$src"
fi

printf 'quickshell hyprland ipc: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
