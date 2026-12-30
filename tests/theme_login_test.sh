#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0080: the theme is applied again at each login (bin/session), before
# the desktop starts, only to the generated files whose theme output
# changed. With the real simurvan binary (SIMURVAN_BIN) and stand-ins for
# Hyprland, client-env, leave-frame and systemd-cat:
#   - setup-user writes the nineteen theme files (ADR 0064; ADR 0235 added
#     Neovim's, ADR 0237 the apps', GTK 3's under the data home) and places
#     the person's own hyprlock.conf, which no theme change writes (ADR
#     0137), and the apps' own configs from skel (gtk-4.0/gtk.css,
#     btop/btop.conf, mpv/mpv.conf, qt6ct/qt6ct.conf, zed/settings.json,
#     qutebrowser/config.py, Code's settings.json; ADR 0237), which no
#     theme change writes either
#   - a changed appearance.theme reaches all nineteen at the next login, and
#     Hyprland starts with them already written
#   - a login where nothing changed writes nothing (each file keeps its time)
#   - an edited file is left alone until the theme changes, then written,
#     the edit kept as .bak
#   - a system.toml that is not valid never stops the login and changes no
#     file; the reason is in the journal (simurvan-theme), not the console
#   - ADR 0093 (audit UI-1): a person the installer never set up (a fresh
#     home) is set up by their first login (setup-user from the checkout's
#     skel), and Hyprland starts with their entry file and the theme
#   - ADR 0135 (audit UI-6): appearance.reduced_motion = true reaches
#     Hyprland and the shell as SIMURVAN_REDUCED_MOTION=1; off by default,
#     and a system.toml that is not valid leaves it off; audit RX-UI-12:
#     it turns the lock screen's animations off too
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
# The nineteen generated files, under the home, and their targets.
files=(.config/hypr/simurvan-theme.lua .config/hypr/simurvan-hyprlock-theme.conf .config/simurvan/theme.json .config/foot/simurvan-theme.ini .config/fuzzel/simurvan-theme.ini .config/mako/simurvan-theme .config/simurvan/nvim-theme.lua
    .config/gtk-4.0/simurvan-theme.css .local/share/themes/Simurvan/gtk-3.0/gtk.css .config/btop/themes/simurvan.theme .config/bat/themes/simurvan.tmTheme .config/simurvan/fzf-theme .config/simurvan/lazygit-theme.yml .config/mpv/simurvan-theme.conf
    .config/imv/config .config/lazydocker/config.yml .config/zed/themes/simurvan.json .config/qt6ct/colors/simurvan.conf .config/qutebrowser/simurvan-theme.py)
targets=(hyprland hyprlock quickshell foot fuzzel mako nvim gtk4 gtk3 btop bat fzf lazygit mpv imv lazydocker zed qt qutebrowser)
# Hyprland: what the theme files held the moment it started.
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
mkdir -p "$WORK/at-hyprland"
for f in $FILES; do
    cp -- "$HOME/$f" "$WORK/at-hyprland/${f//\//_}" 2>/dev/null
done
echo started >>"$WORK/hyprland"
env | sort >"$WORK/hyprland-env"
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
printf '#!/bin/sh\nexec bash %q "$@"\n' "$B/setup-user" >"$bin/setup-user"
chmod +x "$bin"/*

E() { # E CMD...: as the person, with the stand-ins
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" FILES="${files[*]}" HOME="$h" SIMURVAN_SYS="$work/sys" \
        SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" \
        SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" SIMURVAN_SETUP_USER_CMD="$bin/setup-user" SIMURVAN_SKEL="$ROOT/system/usr/share/simurvan/skel" "$@"
}
login() { E bash "$B/session" >"$work/console" 2>&1; }
# THEME's render for the person whose home this is (the lock screen's file
# names their still, ADR 0357).
render_for() { env -u XDG_CONFIG_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME HOME="${c%/.config}" "$BIN" theme render "$@"; }
is_theme() { # is_theme THEME: all nineteen files are THEME's render
    local i
    for i in "${!files[@]}"; do
        cmp -s <(render_for "${targets[$i]}" --theme "$1") "${c%/.config}/${files[$i]}" || return 1
    done
}
started_with() { # started_with THEME: Hyprland started with THEME's nineteen files
    local i
    for i in "${!files[@]}"; do
        cmp -s <(render_for "${targets[$i]}" --theme "$1") "$work/at-hyprland/${files[$i]//\//_}" || return 1
    done
}
times() { local f; for f in "${files[@]}"; do stat -c '%n %Y.%y' -- "${c%/.config}/$f"; done; }
set_theme() { sed -i "s/^theme = .*/theme = \"$1\"/" "$c/simurvan/system.toml"; }
fresh() { rm -rf -- "$work/at-hyprland" "$work/hyprland" "$work/hyprland-env" "$work/journal"; }

check "setup-user runs" E bash "$B/setup-user" >"$work/setup-user.log"
check "setup-user wrote system.toml's theme (sunset, the default: ADR 0231)" is_theme sunset
check "system.toml names the theme" grep -qx 'theme = "sunset"' "$c/simurvan/system.toml"
# ADR 0137 (audit RC-20): the lock screen's own config is the person's,
# from skel; only the variables it sources are the theme's.
check "lock: setup-user placed hyprlock.conf from skel" cmp -s "$ROOT/system/usr/share/simurvan/skel/hypr/hyprlock.conf" "$c/hypr/hyprlock.conf"
# ADR 0237: the apps' own configs take the theme's files in; placed once.
placed_from_skel() {
    local f
    for f in gtk-4.0/gtk.css btop/btop.conf mpv/mpv.conf qt6ct/qt6ct.conf zed/settings.json qutebrowser/config.py; do
        cmp -s "$ROOT/system/usr/share/simurvan/skel/$f" "$c/$f" || return 1
    done
    # Code's, under its own name (with spaces).
    cmp -s "$ROOT/system/usr/share/simurvan/skel/code-oss/settings.json" "$c/Code - OSS/User/settings.json"
}
check "apps: setup-user placed the apps' own configs from skel" placed_from_skel
check "apps: GTK 3's theme is under the data home, not the config home" test -s "$h/.local/share/themes/Simurvan/gtk-3.0/gtk.css"
echo '# my own btop line' >>"$c/btop/btop.conf"
cp -- "$c/btop/btop.conf" "$work/btop-mine"
echo '# my own lock screen line' >>"$c/hypr/hyprlock.conf"
cp -- "$c/hypr/hyprlock.conf" "$work/lock-mine"

# A changed appearance.theme, no setup-user: the next login applies it.
set_theme lapis
fresh
login
check "login: Hyprland started" test -s "$work/hyprland"
check "login: a changed appearance.theme reaches all nineteen files" is_theme lapis
check "login: ... before Hyprland starts (it read lapis's files)" started_with lapis
check "login: nothing on the console" test ! -s "$work/console"
check "login: the files written are named in the journal (simurvan-theme)" grep -qs '^simurvan-theme: .*theme.json' "$work/journal"

# Nothing changed: nothing written, every file keeps its time.
before=$(times)
sleep 1.1
fresh
login
check "again: Hyprland started" test -s "$work/hyprland"
check "again: nothing changed, no file written (times kept)" test "$(times)" = "$before"
check "again: no backup made" test -z "$(find "$c" -name '*simurvan-theme*.bak' -o -name 'theme.json.bak' -o -name '*hyprlock*.bak')"
check "again: nothing said" test ! -s "$work/journal"

# An edit to a generated file: kept while the theme is the same ...
echo '# my own colour' >>"$c/foot/simurvan-theme.ini"
cp -- "$c/foot/simurvan-theme.ini" "$work/edited"
fresh
login
check "edit: kept at a login where the theme did not change" cmp -s "$work/edited" "$c/foot/simurvan-theme.ini"
# ... and set aside when it changes.
set_theme porcelain
fresh
login
check "edit: the theme changed, all nineteen files are the new theme" is_theme porcelain
check "edit: the edited copy is kept as .bak" cmp -s "$work/edited" "$c/foot/simurvan-theme.ini.bak"
check "edit: only the edited file got a .bak" test "$(find "$c" -name '*.bak' | wc -l)" -eq 1
check "edit: the journal names the kept copy" grep -qs '^simurvan-theme: .*foot/simurvan-theme.ini.bak' "$work/journal"
check "lock: the person's hyprlock.conf is as they left it after two theme changes" cmp -s "$work/lock-mine" "$c/hypr/hyprlock.conf"
check "apps: the person's btop.conf is as they left it after two theme changes" cmp -s "$work/btop-mine" "$c/btop/btop.conf"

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
set_theme porcelain
check "override: setup-user with SIMURVAN_THEME=lapis" E SIMURVAN_THEME=lapis bash "$B/setup-user" >>"$work/setup-user.log"
check "override: written" is_theme lapis
fresh
login
check "override: the next login follows appearance.theme (porcelain)" is_theme porcelain

# ADR 0135 (audit UI-6): reduced motion, from this person's system.toml.
reduced() { grep -qx SIMURVAN_REDUCED_MOTION=1 "$work/hyprland-env"; }
moving() { test -e "$work/hyprland-env" && ! grep -q '^SIMURVAN_REDUCED_MOTION=' "$work/hyprland-env"; }
set_motion() { sed -i "s/^reduced_motion = .*/reduced_motion = $1/" "$c/simurvan/system.toml"; }
fresh
login
check "motion: the example names reduced_motion, off" grep -qx 'reduced_motion = false' "$c/simurvan/system.toml"
check "motion: off by default (no SIMURVAN_REDUCED_MOTION)" moving
set_motion true
fresh
login
check "motion: appearance.reduced_motion = true reaches Hyprland and the shell" reduced
lock_anim() { grep -qx "    enabled = $1" "$work/at-hyprland/.config_hypr_simurvan-hyprlock-theme.conf"; }
check "motion: ... and the lock screen, its animations off (audit RX-UI-12)" lock_anim 0
check "motion: ... nothing on the console" test ! -s "$work/console"
set_theme lajvrad
fresh
login
check "motion: a system.toml that is not valid: the login goes on" test -s "$work/hyprland"
check "motion: ... and the motion is left as it was (on)" moving
set_theme porcelain
set_motion false
fresh
login
check "motion: back to false, motion again" moving
check "motion: ... and the lock screen's animations on again" lock_anim 1

# ADR 0093 (audit UI-1): a person added after the install (useradd -m: an
# empty home) logs in. Before, Hyprland started with no entry file: its own
# config, not the desktop.
h2=$work/home2
mkdir -p "$h2"
fresh
E HOME="$h2" bash "$B/session" >"$work/console" 2>&1
c=$h2/.config
check "new person: Hyprland started" test -s "$work/hyprland"
check "new person: their entry file is Simurvan's (it loads the desktop)" cmp -s "$ROOT/system/usr/share/simurvan/skel/hypr/hyprland.lua" "$c/hypr/hyprland.lua"
layer_placed() { local f; for f in monitors env input look apps autostart rules keys; do test -s "$c/simurvan/$f.lua" || return 1; done; }
check "new person: ... with their user layer" layer_placed
check "new person: ... and system.toml" grep -qx 'theme = "sunset"' "$c/simurvan/system.toml"
check "new person: the theme's nineteen files" is_theme sunset
check "new person: GTK 3's theme is under their data home" test -s "$h2/.local/share/themes/Simurvan/gtk-3.0/gtk.css"
check "new person: the apps' own configs placed from skel" placed_from_skel
check "new person: ... before Hyprland starts" started_with sunset
check "new person: nothing on the console" test ! -s "$work/console"
before=$(times)
sleep 1.1
fresh
E HOME="$h2" bash "$B/session" >"$work/console" 2>&1
check "new person, next login: set up once (no file written again)" test "$(times)" = "$before"
check "new person, next login: Hyprland started" test -s "$work/hyprland"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
