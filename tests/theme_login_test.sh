#!/usr/bin/env bash
# ADR 0080: the theme is applied again at each login (bin/session), before
# the desktop starts, only to the generated files whose theme output
# changed. With the real simurvan binary (SIMURVAN_BIN) and stand-ins for
# Hyprland, client-env, leave-frame and systemd-cat:
#   - setup-user writes the six theme files (ADR 0064)
#   - a changed appearance.theme reaches all six at the next login, and
#     Hyprland starts with them already written
#   - a login where nothing changed writes nothing (each file keeps its time)
#   - an edited file is left alone until the theme changes, then written,
#     the edit kept as .bak
#   - a system.toml that is not valid never stops the login and changes no
#     file; the reason is in the journal (simurvan-theme), not the console
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/system/usr/share/simurvan/bin
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
if [[ ! -x $BIN ]]; then
    echo "FAIL: no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)" >&2
    exit 1
fi
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT
bin=$work/bin
h=$work/home
c=$h/.config
mkdir -p "$bin" "$h"
# The real binary, a little slow: a session that did not wait for it would
# start Hyprland before the files are written.
printf '#!/bin/sh\nsleep 0.3\nexec %q "$@"\n' "$BIN" >"$bin/simurvan"
# Hyprland: what the theme files held the moment it started.
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
mkdir -p "$WORK/at-hyprland"
for f in hypr/simurvan-theme.lua hypr/hyprlock.conf simurvan/theme.json foot/simurvan-theme.ini fuzzel/simurvan-theme.ini mako/simurvan-theme; do
    cp -- "$HOME/.config/$f" "$WORK/at-hyprland/${f//\//_}" 2>/dev/null
done
echo started >>"$WORK/hyprland"
S
# systemd-cat: runs the command after --; without one, keeps what it reads
# as the journal of its tag.
cat >"$bin/systemd-cat" <<'S'
#!/usr/bin/env bash
tag=
while (($#)); do
    case $1 in
        -t) tag=$2; shift 2 ;;
        -p) shift 2 ;;
        --) shift; exec "$@" ;;
        *) shift ;;
    esac
done
while IFS= read -r l; do echo "$tag: $l" >>"$WORK/journal"; done
S
printf '#!/bin/sh\nexit 0\n' >"$bin/client-env"
printf '#!/bin/sh\nexit 1\n' >"$bin/leave-frame"
chmod +x "$bin"/*

E() { # E CMD...: as the person, with the stand-ins
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" HOME="$h" SIMURVAN_SYS="$work/sys" \
        SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" \
        SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" SIMURVAN_SKEL="$ROOT/system/usr/share/simurvan/skel" "$@"
}
login() { E bash "$B/session" >"$work/console" 2>&1; }
files=(hypr/simurvan-theme.lua hypr/hyprlock.conf simurvan/theme.json foot/simurvan-theme.ini fuzzel/simurvan-theme.ini mako/simurvan-theme)
targets=(hyprland hyprlock quickshell foot fuzzel mako)
is_theme() { # is_theme THEME: all six files are THEME's render
    local i
    for i in "${!files[@]}"; do
        cmp -s <("$BIN" theme render "${targets[$i]}" --theme "$1") "$c/${files[$i]}" || return 1
    done
}
started_with() { # started_with THEME: Hyprland started with THEME's six files
    local i
    for i in "${!files[@]}"; do
        cmp -s <("$BIN" theme render "${targets[$i]}" --theme "$1") "$work/at-hyprland/${files[$i]//\//_}" || return 1
    done
}
times() { local f; for f in "${files[@]}"; do stat -c '%n %Y.%y' -- "$c/$f"; done; }
set_theme() { sed -i "s/^theme = .*/theme = \"$1\"/" "$c/simurvan/system.toml"; }
fresh() { rm -rf -- "$work/at-hyprland" "$work/hyprland" "$work/journal"; }

check "setup-user runs" E bash "$B/setup-user" >"$work/setup-user.log"
check "setup-user wrote system.toml's theme (chini)" is_theme chini
check "system.toml names the theme" grep -qx 'theme = "chini"' "$c/simurvan/system.toml"

# A changed appearance.theme, no setup-user: the next login applies it.
set_theme lajvard
fresh
login
check "login: Hyprland started" test -s "$work/hyprland"
check "login: a changed appearance.theme reaches all six files" is_theme lajvard
check "login: ... before Hyprland starts (it read lajvard's files)" started_with lajvard
check "login: nothing on the console" test ! -s "$work/console"
check "login: the files written are named in the journal (simurvan-theme)" grep -qs '^simurvan-theme: .*theme.json' "$work/journal"

# Nothing changed: nothing written, every file keeps its time.
before=$(times)
sleep 1.1
fresh
login
check "again: Hyprland started" test -s "$work/hyprland"
check "again: nothing changed, no file written (times kept)" test "$(times)" = "$before"
check "again: no backup made" test -z "$(find "$c" -name '*simurvan-theme*.bak' -o -name 'theme.json.bak' -o -name 'hyprlock.conf.bak')"
check "again: nothing said" test ! -s "$work/journal"

# An edit to a generated file: kept while the theme is the same ...
echo '# my own colour' >>"$c/foot/simurvan-theme.ini"
cp -- "$c/foot/simurvan-theme.ini" "$work/edited"
fresh
login
check "edit: kept at a login where the theme did not change" cmp -s "$work/edited" "$c/foot/simurvan-theme.ini"
# ... and set aside when it changes.
set_theme chini
fresh
login
check "edit: the theme changed, all six files are the new theme" is_theme chini
check "edit: the edited copy is kept as .bak" cmp -s "$work/edited" "$c/foot/simurvan-theme.ini.bak"
check "edit: only the edited file got a .bak" test "$(find "$c" -name '*.bak' | wc -l)" -eq 1
check "edit: the journal names the kept copy" grep -qs '^simurvan-theme: .*foot/simurvan-theme.ini.bak' "$work/journal"

# A system.toml that is not valid: the login goes on, no file changes.
before=$(times)
set_theme lajvrad
fresh
login
check "bad config: Hyprland still started" test -s "$work/hyprland"
check "bad config: no file changed" test "$(times)" = "$before"
check "bad config: the reason is in the journal" grep -qs '^simurvan-theme: .*lajvrad' "$work/journal"
check "bad config: nothing on the console" test ! -s "$work/console"

# setup-user's SIMURVAN_THEME (screenshots, tests) lasts until the next
# login, which follows appearance.theme again.
set_theme chini
check "override: setup-user with SIMURVAN_THEME=lajvard" E SIMURVAN_THEME=lajvard bash "$B/setup-user" >>"$work/setup-user.log"
check "override: written" is_theme lajvard
fresh
login
check "override: the next login follows appearance.theme (chini)" is_theme chini

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
