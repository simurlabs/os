#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0237: all supported apps follow the theme. With the real simurvan binary
# (SIMURVAN_BIN) and the real apps, for all ten themes:
#   - GTK 4's and GTK 3's files load in GTK's own CSS parsers without an
#     error (GTK 3's imports adw-gtk3, from adw-gtk-theme)
#   - libadwaita, started under a display, draws with the theme's colours,
#     through the gtk.css placed from skel, only in the theme's own dark or
#     light; it takes that from GSettings through the settings portal, and
#     follows a change while it runs
#   - btop, fzf and LazyGit, run in a terminal as a person would, draw the
#     theme's colours; bat, after `bat cache --build`, colours code with
#     Neovim's syntax colours; mpv reads its file through the mpv.conf
#     placed from skel without one option it does not know
#   - checks that would pass anything are caught: a planted broken file, a
#     gtk.css without the import, another theme's colours
#   - imv, under a display, draws the theme's background and overlay
#     through its one config; one of the person's own is kept and read
#   - LazyDocker, in a terminal, draws its borders in the theme's terminal
#     colours by name; its YAML is LazyDocker's own parser's to refuse
#   - Zed's theme family passes Zed's theme schema, with no key the
#     schema does not know
#   - a Qt app (PyQt6) gets the theme's palette through qt6ct and the
#     qt6ct.conf placed from skel; the session sets QT_QPA_PLATFORMTHEME
#     only where qt6ct is installed
#   - qutebrowser's config.py placed from skel, with the theme's file,
#     sets only options qutebrowser has, each a value its own type takes
#   - Code's and Zed's settings placed from skel are valid
#   - Simurvan's bashrc hands fzf, LazyGit and bat their files (the
#     person's own variables and config win; Sunset's shipped files on an
#     account with none), and builds bat's cache in the background once
#     after a theme change
#   - stage.sh ships every theme's app files, and Chromium's initial
#     preferences (new profiles on the GTK theme)
# shellcheck disable=SC2016  # $ in the inner sh -c, python -c and bash scripts is theirs, not this shell's
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
CHECK=$ROOT/tests/apps_check.py
PY=${PYTHON:-python3}
if [[ ! -x $BIN ]]; then
    echo "FAIL: no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)" >&2
    exit 1
fi
missing=
for c in "$PY" xvfb-run dbus-run-session btop bat fzf lazygit mpv git flock imv-x11 lazydocker import curl lua; do
    command -v "$c" >/dev/null 2>&1 || missing+=" $c"
done
"$PY" -c 'import jsonschema, PyQt6.QtWidgets' 2>/dev/null || missing+=" python-jsonschema/python-pyqt6"
# qt6ct's plugin (QT6CT_PLUGIN where Qt keeps its plugins elsewhere).
[[ -e ${QT6CT_PLUGIN:-/usr/lib/qt6/plugins/platformthemes/libqt6ct.so} ]] || missing+=" qt6ct"
# qutebrowser's own Python package (its option list and types); QUTE_DIR is
# the directory it is in, found when it is installed.
QUTE_DIR=${QUTE_DIR:-$("$PY" -c 'import os, qutebrowser; print(os.path.dirname(os.path.dirname(qutebrowser.__file__)))' 2>/dev/null)}
[[ -n $QUTE_DIR && -d $QUTE_DIR/qutebrowser ]] || missing+=" qutebrowser"
[[ -d /usr/share/themes/adw-gtk3/gtk-3.0 && -d /usr/share/themes/adw-gtk3-dark/gtk-3.0 ]] || missing+=" adw-gtk-theme"
if [[ -n $missing ]]; then
    echo "FAIL: missing:$missing" >&2
    exit 1
fi
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
fails() { ! "$@"; }
has() { # has OUTPUT LINE...: OUTPUT holds every LINE (case aside)
    local o=$1 l
    shift
    for l; do grep -qixF -- "$l" <<<"$o" || return 1; done
}

work=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT
# btop as a copy: the package gives it a file capability (cap_perfmon, its
# `make setcap`), and a container without that capability in its bounding
# set refuses to start it (execve: EPERM). The copy carries none and draws
# the same; the theme it reads is the home's own.
BTOP=$work/bin/btop
install -D -m 0755 -- "$(command -v btop)" "$BTOP"
THEMES=(night porcelain lapis soar calm sunrise lagoon valley dawn sunset)

# A home with `simurvan theme apply` run in it, as a login does: H is the
# home; the apps are pointed at it through XDG_* (no GSettings is written:
# it is not the account's own home).
home() { # home NAME THEME
    H=$work/$1
    rm -rf -- "$H"
    mkdir -p -- "$H/.config" "$H/run"
    chmod 700 -- "$H/run"
    as "$H" "$BIN" theme apply --force --theme "$2" >"$H/apply.log" 2>&1
}
as() { # as HOME CMD...: as the person whose home it is
    local h=$1
    shift
    env -i PATH="$PATH" HOME="$h" TERM=xterm-256color COLORTERM=truecolor LANG=C.UTF-8 \
        XDG_CONFIG_HOME="$h/.config" XDG_DATA_HOME="$h/.local/share" XDG_STATE_HOME="$h/.local/state" \
        XDG_CACHE_HOME="$h/.cache" XDG_RUNTIME_DIR="$h/run" "$@"
}
val() { # val FILE REGEX: the first group of REGEX's first match in FILE
    sed -nE "s/$2/\\1/p" -- "$1" | head -n 1
}
term() { # term HOME SECONDS KEYS CMD...: the colours drawn, and its exit
    local h=$1
    shift
    as "$h" "$PY" "$CHECK" term "$1" "$2" -- "${@:3}"
}

# ---- GTK's own parsers, every theme
for t in "${THEMES[@]}"; do
    "$BIN" theme render gtk4 --theme "$t" --output "$work/gtk4-$t.css"
    "$BIN" theme render gtk3 --theme "$t" --output "$work/gtk3-$t.css"
done
check "GTK 4 parses all ten themes' files without an error" \
    xvfb-run -a "$PY" "$CHECK" css 4 "$work"/gtk4-*.css
check "GTK 3 parses all ten themes' files (adw-gtk3 imported) without an error" \
    xvfb-run -a "$PY" "$CHECK" css 3 "$work"/gtk3-*.css
# Planted: a parser check that passes anything would pass these.
cp -- "$work/gtk4-sunset.css" "$work/bad4.css"
# GTK 4 reads a custom property's value only where it is used, so a broken
# colour in one is no parsing error (the libadwaita checks below catch
# that); in a property of its own it is.
printf '\nwindow { background-color: #12345; }\n' >>"$work/bad4.css"
cp -- "$work/gtk3-porcelain.css" "$work/bad3.css"
printf '\n@define-color window_bg_color rgb(1, 2;\n' >>"$work/bad3.css"
check "planted: GTK 4's parser catches a broken colour in a rule" fails xvfb-run -a "$PY" "$CHECK" css 4 "$work/bad4.css"
check "planted: GTK 3's parser catches a broken colour" fails xvfb-run -a "$PY" "$CHECK" css 3 "$work/bad3.css"

# ---- libadwaita, a dark and a light theme
# GSettings is the keyfile backend in the person's config home; the
# settings portal (xdg-desktop-portal, with -gtk answering Settings from
# GSettings) is started by D-Bus when libadwaita asks, as on the desktop.
adw_expect() { # adw_expect THEME DARK [THEN_SCHEME THEN_DARK]: libadwaita's colours as the file gives them
    local f=$H/.config/gtk-4.0/simurvan-theme.css n first=1
    printf '{"dark": %s, "colours": {' "$2"
    for n in window-bg-color window-fg-color view-bg-color headerbar-bg-color sidebar-bg-color card-bg-color popover-bg-color accent-bg-color accent-fg-color destructive-bg-color success-bg-color warning-bg-color error-bg-color; do
        ((first)) || printf ', '
        first=0
        printf '"%s": "%s"' "$n" "$(val "$f" "^ *--$n: (#[0-9A-Fa-f]{6});")"
    done
    printf '}'
    if [[ -n ${3:-} ]]; then
        printf ', "then": {"keyfile": "%s", "write": "[org/gnome/desktop/interface]\\ncolor-scheme='"'"'%s'"'"'\\n", "dark": %s}' \
            "$H/.config/glib-2.0/settings/keyfile" "$3" "$4"
    fi
    printf '}\n'
}
scheme() { # scheme SCHEME: GSettings' color-scheme in H
    mkdir -p -- "$H/.config/glib-2.0/settings" "$H/.config/xdg-desktop-portal"
    printf "[org/gnome/desktop/interface]\ncolor-scheme='%s'\n" "$1" >"$H/.config/glib-2.0/settings/keyfile"
    # The desktop's portals.conf hands Settings to -gtk (Hyprland's portal
    # has none); here only -gtk is asked.
    printf '[preferred]\ndefault=gtk\n' >"$H/.config/xdg-desktop-portal/portals.conf"
}
adw() { # adw EXPECT [ENV...]: libadwaita under a display and a session bus
    local e=$1
    shift
    as "$H" env GSETTINGS_BACKEND=keyfile GDK_BACKEND=x11 "$@" \
        xvfb-run -a dbus-run-session -- "$PY" "$CHECK" adw "$e" >>"$H/adw.log" 2>&1
}
for pair in sunset:true:prefer-dark:prefer-light:false porcelain:false:prefer-light:prefer-dark:true; do
    IFS=: read -r t dark want other then_dark <<<"$pair"
    home "adw-$t" "$t"
    check "$t: setup placed gtk-4.0/gtk.css, which takes the theme's file in" grep -q '@import url("simurvan-theme.css")' "$H/.config/gtk-4.0/gtk.css"
    scheme "$want"
    adw_expect "$t" "$dark" "$other" "$then_dark" >"$H/expect.json"
    check "$t: libadwaita through the settings portal: the theme's $want and its colours, then a change while it runs" adw "$H/expect.json"
    scheme "$want"
    adw_expect "$t" "$dark" >"$H/expect-gs.json"
    check "$t: libadwaita without the portal (GSettings): the same" adw "$H/expect-gs.json" ADW_DISABLE_PORTAL=1
    # Only the theme's own variant: in the other, libadwaita keeps its own.
    scheme "$other"
    adw_expect "$t" "$then_dark" >"$H/expect-other.json"
    check "$t: in the other scheme ($other) the theme's colours are not used" fails adw "$H/expect-other.json"
    # Planted: a broken colour in the theme's file is not passed.
    cp -- "$H/.config/gtk-4.0/simurvan-theme.css" "$H/theme.css"
    sed -i -E 's/^( *--window-bg-color: )#[0-9A-Fa-f]{6};/\1#12345;/' "$H/.config/gtk-4.0/simurvan-theme.css"
    check "planted: $t: a broken window colour in the theme's file is not passed" fails adw "$H/expect-gs.json" ADW_DISABLE_PORTAL=1
    cp -- "$H/theme.css" "$H/.config/gtk-4.0/simurvan-theme.css"
    # Planted: without the import, the probe must not see the theme.
    scheme "$want"
    printf '/* mine */\n' >"$H/.config/gtk-4.0/gtk.css"
    check "planted: $t: a gtk.css without the import gives libadwaita's own colours" fails adw "$H/expect-gs.json" ADW_DISABLE_PORTAL=1
done

# ---- The terminal's apps, every theme
printf 'fn main() {\n    let x = "hi"; // a note\n}\n' >"$work/sample.rs"
git init -q "$work/repo" && printf 'x\n' >"$work/repo/f" && git -C "$work/repo" add f &&
    git -C "$work/repo" -c user.name=t -c user.email=t@t commit -qm one
for t in "${THEMES[@]}"; do
    home "apps-$t" "$t"
    c=$H/.config
    # btop through the btop.conf placed from skel.
    bg=$(val "$c/btop/themes/simurvan.theme" '^theme\[main_bg\]="(#[0-9A-Fa-f]{6})"')
    fg=$(val "$c/btop/themes/simurvan.theme" '^theme\[main_fg\]="(#[0-9A-Fa-f]{6})"')
    out=$(cd "$work" && term "$H" 2 q "$BTOP")
    check "$t: btop draws the theme's background $bg and text $fg" has "$out" "exit 0" "bg $bg" "fg $fg"
    has "$out" "exit 0" "bg $bg" "fg $fg" || printf '  btop: %s; %s\n' "$(grep -m1 '^exit ' <<<"$out")" "$(grep -m1 '^text ' <<<"$out")"
    # fzf through the file the bashrc hands it.
    bg=$(val "$c/simurvan/fzf-theme" '.*[=,]bg:(#[0-9A-Fa-f]{6}).*')
    sel=$(val "$c/simurvan/fzf-theme" '.*,bg\+:(#[0-9A-Fa-f]{6}).*')
    out=$(term "$H" 1.5 '\x1b' env FZF_DEFAULT_OPTS_FILE="$c/simurvan/fzf-theme" FZF_DEFAULT_COMMAND='printf "alpha\nbeta\n"' fzf)
    check "$t: fzf draws the theme's background $bg and selection $sel" has "$out" "bg $bg" "bg $sel"
    # LazyGit, the theme's file first in LG_CONFIG_FILE.
    border=$(val "$c/simurvan/lazygit-theme.yml" '^ *activeBorderColor: \["(#[0-9A-Fa-f]{6})".*')
    out=$(cd "$work/repo" && term "$H" 2 q env LG_CONFIG_FILE="$c/simurvan/lazygit-theme.yml" lazygit)
    check "$t: LazyGit draws the theme's border $border" has "$out" "exit 0" "fg $border"
    # bat, from its cache.
    kw=$(grep -A6 '<string>keyword, ' "$c/bat/themes/simurvan.tmTheme" | sed -nE 's/.*<string>(#[0-9A-Fa-f]{6})<\/string>.*/\1/p' | head -n 1)
    cm=$(grep -A6 '<string>comment, ' "$c/bat/themes/simurvan.tmTheme" | sed -nE 's/.*<string>(#[0-9A-Fa-f]{6})<\/string>.*/\1/p' | head -n 1)
    out=$(as "$H" sh -c 'bat cache --build >/dev/null && bat --theme=simurvan --color=always --style=plain --paging=never "$1"' sh "$work/sample.rs" |
        "$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import apps_check as a; print("\n".join(a.colours(sys.stdin.buffer.read())))' "$ROOT/tests")
    check "$t: bat colours keywords $kw and comments $cm (Neovim's colours)" has "$out" "fg $kw" "fg $cm"
    # mpv through the mpv.conf placed from skel.
    out=$(as "$H" timeout 60 mpv -v --vo=null --ao=null 'av://lavfi:color=c=black:d=0.2' 2>&1)
    mpv_ok() { grep -q 'Reading config file .*/mpv/simurvan-theme.conf' <<<"$out" && ! grep -qiE "unknown key|Error parsing|setting option .* failed" <<<"$out"; }
    check "$t: mpv reads its theme file through mpv.conf, every option known" mpv_ok
done
# Planted: another theme's file is told apart (the colour checks look).
H=$work/apps-sunset
out=$(cd "$work" && term "$H" 2 q "$BTOP")
other=$(val "$work/apps-porcelain/.config/btop/themes/simurvan.theme" '^theme\[main_bg\]="(#[0-9A-Fa-f]{6})"')
check "planted: btop's colour check does not pass another theme's background" fails has "$out" "bg $other"

# ---- imv, a dark and a light theme, under a display of 24-bit colour
"$PY" - "$work/square.ppm" <<'P'
import sys
# A small square picture (P6), so the background shows either side of it.
open(sys.argv[1], "wb").write(b"P6 16 16 255\n" + bytes([200, 40, 40]) * 256)
P
imv_expect() { # imv_expect CONFIG: what imv should draw, from its config
    printf '{"background": "#%s", "overlay": "#%s", "overlay_text": "#%s"}\n' \
        "$(val "$1" '^background = ([0-9A-F]{6})$')" "$(val "$1" '^overlay_background_color = ([0-9A-F]{6})$')" \
        "$(val "$1" '^overlay_text_color = ([0-9A-F]{6})$')"
}
imv_run() { # imv_run EXPECT: imv, its overlay shown, in H
    as "$H" xvfb-run -a -s "-screen 0 1280x800x24" "$PY" "$CHECK" imv "$1" -- imv-x11 -c overlay "$work/square.ppm" >>"$H/imv.log" 2>&1
}
for t in night porcelain; do
    home "imv-$t" "$t"
    imv_expect "$H/.config/imv/config" >"$H/imv.json"
    check "$t: imv draws the theme's background, overlay and its text" imv_run "$H/imv.json"
done
# Planted: another theme's colours are told apart.
H=$work/imv-night
check "planted: imv's check does not pass another theme's colours" fails imv_run "$work/imv-porcelain/imv.json"
# A config of the person's own (there before the theme's first apply) is
# theirs: said once, kept through theme changes, and what imv reads.
H=$work/imv-mine
mkdir -p -- "$H/.config/imv" "$H/run" && chmod 700 -- "$H/run"
printf '[options]\nbackground = 102030\n' >"$H/.config/imv/config"
as "$H" "$BIN" theme apply --force --theme sunset >"$H/apply1.log" 2>&1
check "imv: the person's own config is said once" grep -q 'imv reads only that file' "$H/apply1.log"
as "$H" "$BIN" theme apply --theme dawn >"$H/apply2.log" 2>&1
check "imv: ... kept through a theme change" cmp -s "$H/.config/imv/config" <(printf '[options]\nbackground = 102030\n')
check "imv: ... and not said again" fails grep -q 'imv reads only that file' "$H/apply2.log"
printf '{"background": "#102030"}\n' >"$H/imv-mine.json"
imv_bg() { as "$H" xvfb-run -a -s "-screen 0 1280x800x24" "$PY" "$CHECK" imv "$H/imv-mine.json" -- imv-x11 "$work/square.ppm" >>"$H/imv.log" 2>&1; }
check "imv: ... and imv draws the person's background" imv_bg

# ---- LazyDocker, every theme, in a terminal with no Docker to reach
# (it still draws its panels): the active panel's border in the theme's
# colour, by its number in the terminal's sixteen.
docker_term() { # docker_term HOME: lazydocker's colours by number
    as "$1" env DOCKER_HOST="unix://$work/no-docker.sock" "$PY" "$CHECK" term 3 q -- lazydocker
}
ansi_no() { # ansi_no NAME: the terminal colour's number
    local i=0 n
    for n in black red green yellow blue magenta cyan white; do
        [[ $n == "$1" ]] && { echo "$i"; return; }
        i=$((i + 1))
    done
    echo default
}
for t in "${THEMES[@]}"; do
    home "docker-$t" "$t"
    name=$(val "$H/.config/lazydocker/config.yml" '^ *activeBorderColor: \[([a-z]+), bold\]$')
    out=$(docker_term "$H")
    check "$t: LazyDocker draws its active border in the theme's $name ($(ansi_no "$name")) and the others in the text's" \
        has "$out" "exit 0" "border fg $(ansi_no "$name")" "border fg default"
done
# Planted: LazyDocker's own colours (an empty config, as it makes one) are
# told apart: its own active border is green (2), Sunset's is not.
H=$work/docker-sunset
want=$(ansi_no "$(val "$H/.config/lazydocker/config.yml" '^ *activeBorderColor: \[([a-z]+), bold\]$')")
check "Sunset's LazyDocker border is not LazyDocker's own green" test "$want" != 2
mv -- "$H/.config/lazydocker/config.yml" "$H/ours.yml"
: >"$H/.config/lazydocker/config.yml"
out=$(docker_term "$H")
check "planted: LazyDocker's own colours are not the theme's ($want)" fails has "$out" "border fg $want"
# The empty file it makes is the theme's to write, at the next apply.
as "$H" "$BIN" theme apply --theme sunset >/dev/null 2>&1
check "LazyDocker: an empty config.yml (as it makes one) is written with the theme's" cmp -s "$H/.config/lazydocker/config.yml" "$H/ours.yml"
# Planted: a broken YAML is LazyDocker's own parser's to refuse.
printf 'gui:\n  theme: [\n' >"$H/.config/lazydocker/config.yml"
out=$(docker_term "$H")
check "planted: LazyDocker refuses a broken config" fails has "$out" "exit 0"

# ---- Zed's theme family against Zed's own schema
schema=$work/zed.schema
check "Zed's theme schema is fetched" curl -sfL --retry 3 -o "$schema" https://zed.dev/schema/themes/v0.2.0.json
for t in "${THEMES[@]}"; do
    "$BIN" theme render zed --theme "$t" --output "$work/zed-$t.json"
done
check "Zed: all ten themes' families pass the schema, every style key the schema's" "$PY" "$CHECK" zed "$schema" "$work"/zed-*.json
"$PY" - "$work/zed-night.json" "$work/zed-bad.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))
d["themes"][0]["style"]["editor.made_up"] = "#000000"
json.dump(d, open(sys.argv[2], "w"))
P
check "planted: Zed's check catches a key the schema does not know" fails "$PY" "$CHECK" zed "$schema" "$work/zed-bad.json"
"$PY" - "$work/zed-night.json" "$work/zed-bad2.json" <<'P'
import json, sys
d = json.load(open(sys.argv[1]))
d["themes"][0]["appearance"] = "dim"
json.dump(d, open(sys.argv[2], "w"))
P
check "planted: Zed's check catches a value the schema refuses" fails "$PY" "$CHECK" zed "$schema" "$work/zed-bad2.json"
jsonc() { # jsonc FILE KEY VALUE: FILE is JSON with // comments, KEY's value VALUE
    "$PY" - "$@" <<'P'
import json, re, sys
text = re.sub(r"(?m)^\s*//.*$", "", open(sys.argv[1]).read())
sys.exit(json.loads(text).get(sys.argv[2]) != json.loads(sys.argv[3]))
P
}
check "Zed's settings placed from skel choose the theme Simurvan" jsonc "$ROOT/system/usr/share/simurvan/skel/zed/settings.json" theme '"Simurvan"'
check "Code's settings placed from skel follow the desktop's dark or light" \
    jsonc "$ROOT/system/usr/share/simurvan/skel/code-oss/settings.json" window.autoDetectColorScheme true

# ---- Qt, through qt6ct: the palette a Qt app gets
qt_expect() { # qt_expect CONF: the active colours by role, from qt6ct's file
    "$PY" - "$1" <<'P'
import json, sys
roles = ["WindowText", "Button", "Light", "Midlight", "Dark", "Mid", "Text", "BrightText", "ButtonText", "Base",
         "Window", "Shadow", "Highlight", "HighlightedText", "Link", "LinkVisited", "AlternateBase", "NoRole",
         "ToolTipBase", "ToolTipText", "PlaceholderText", "Accent"]
line = next(l for l in open(sys.argv[1]) if l.startswith("active_colors="))
cols = ["#" + c.strip()[3:].upper() for c in line.split("=", 1)[1].split(",")]
want = dict(zip(roles, cols))
want.pop("NoRole")
print(json.dumps(want))
P
}
qt_run() { # qt_run EXPECT [ENV...]: a Qt app in H, offscreen
    local e=$1
    shift
    as "$H" env QT_QPA_PLATFORM=offscreen "$@" "$PY" "$CHECK" qt "$e" >>"$H/qt.log" 2>&1
}
for t in "${THEMES[@]}"; do
    home "qt-$t" "$t"
    qt_expect "$H/.config/qt6ct/colors/simurvan.conf" >"$H/qt.json"
    check "$t: a Qt app gets the theme's palette through qt6ct" qt_run "$H/qt.json" QT_QPA_PLATFORMTHEME=qt6ct
done
H=$work/qt-sunset
check "planted: without qt6ct, Qt's own palette is not passed" fails qt_run "$H/qt.json"
check "planted: another theme's palette is not passed" fails qt_run "$work/qt-porcelain/qt.json" QT_QPA_PLATFORMTHEME=qt6ct
printf '[Appearance]\nstyle=Fusion\n' >"$H/.config/qt6ct/qt6ct.conf"
check "planted: a qt6ct.conf without the theme's palette is not passed" fails qt_run "$H/qt.json" QT_QPA_PLATFORMTHEME=qt6ct
# The session's environment: QT_QPA_PLATFORMTHEME where qt6ct is installed.
env_qt() { SIMURVAN_ROOT=$1 lua -e 'hl = { env = function(k, v) if k == "QT_QPA_PLATFORMTHEME" then io.write(v) end end }' "$ROOT/system/usr/share/simurvan/hypr/env.lua"; }
mkdir -p "$work/root-qt/usr/lib/qt6/plugins/platformthemes" "$work/root-none"
: >"$work/root-qt/usr/lib/qt6/plugins/platformthemes/libqt6ct.so"
check "the session sets QT_QPA_PLATFORMTHEME=qt6ct where qt6ct is installed" test "$(env_qt "$work/root-qt")" = qt6ct
check "... and nothing where it is not" test -z "$(env_qt "$work/root-none")"

# ---- qutebrowser: config.py placed from skel, with the theme's file
for t in "${THEMES[@]}"; do
    home "qute-$t" "$t"
    out=$(as "$H" env QT_QPA_PLATFORM=offscreen "$PY" "$CHECK" qute "$QUTE_DIR" "$H/.config/qutebrowser/config.py" 2>&1)
    rc=$?
    qute_ok() { ((rc == 0)) && grep -q '"autoconfig": 1' <<<"$out" && grep -qF "\"sourced\": [\"$H/.config/qutebrowser/simurvan-theme.py\"]" <<<"$out"; }
    check "$t: qutebrowser's config.py sources the theme's file; every option and colour qutebrowser's own" qute_ok
done
H=$work/qute-sunset
cp -- "$H/.config/qutebrowser/simurvan-theme.py" "$H/theme.py"
printf 'c.colors.statusbar.made_up.fg = "#FFFFFF"\n' >>"$H/.config/qutebrowser/simurvan-theme.py"
qute_run() { as "$H" env QT_QPA_PLATFORM=offscreen "$PY" "$CHECK" qute "$QUTE_DIR" "$H/.config/qutebrowser/config.py" >>"$H/qute.log" 2>&1; }
check "planted: qutebrowser's check catches an option it does not have" fails qute_run
cp -- "$H/theme.py" "$H/.config/qutebrowser/simurvan-theme.py"
printf 'c.colors.hints.bg = "#12345"\n' >>"$H/.config/qutebrowser/simurvan-theme.py"
check "planted: qutebrowser's check catches a colour its type refuses" fails qute_run

# ---- Simurvan's bashrc
rc=$work/bashrc
sed "s#/usr/share/simurvan/themes/apps/sunset#$work/shipped#" "$ROOT/system/usr/share/simurvan/bash/bashrc" >"$rc"
mkdir -p "$work/shipped"
for a in fzf:fzf-theme lazygit:lazygit-theme.yml; do
    "$BIN" theme render "${a%%:*}" --theme sunset --output "$work/shipped/${a#*:}"
done
shell() { # shell HOME: an interactive bash reading Simurvan's bashrc, then stdin
    # The prompt's own escapes (title, folder, marks) are taken out, so
    # what the commands print is a line of its own.
    as "$1" bash --norc -i 2>/dev/null | sed -E $'s/\e\\][^\a]*\a//g; s/\e\\[[0-9;]*m//g'
}
home bash-1 lapis
out=$(printf '. %q\necho "fzf=$FZF_DEFAULT_OPTS_FILE"\necho "lg=$LG_CONFIG_FILE"\n' "$rc" | shell "$H")
check "bashrc: fzf gets the theme's file" has "$out" "fzf=$H/.config/simurvan/fzf-theme"
check "bashrc: LazyGit gets the theme's file" has "$out" "lg=$H/.config/simurvan/lazygit-theme.yml"
mkdir -p "$H/.config/lazygit" && printf 'gui:\n  showIcons: true\n' >"$H/.config/lazygit/config.yml"
out=$(printf '. %q\necho "lg=$LG_CONFIG_FILE"\n' "$rc" | shell "$H")
check "bashrc: with a config.yml of the person's, LazyGit reads it after the theme's (theirs wins)" \
    has "$out" "lg=$H/.config/simurvan/lazygit-theme.yml,$H/.config/lazygit/config.yml"
home bash-mine lapis
out=$(printf 'export FZF_DEFAULT_OPTS_FILE=/mine LG_CONFIG_FILE=/mine.yml BAT_THEME=Mine\n. %q\necho "fzf=$FZF_DEFAULT_OPTS_FILE"\necho "lg=$LG_CONFIG_FILE"\nsleep 3\necho "bat=$BAT_THEME"\n' "$rc" | shell "$H")
check "bashrc: the person's own variables are kept" has "$out" "fzf=/mine" "lg=/mine.yml" "bat=Mine"
check "bashrc: ... and with their BAT_THEME, no cache is built" test ! -e "$H/.cache/bat/themes.bin"
# An account that never logged in to the desktop.
H=$work/bash-ssh
mkdir -p "$H/run" && chmod 700 "$H/run"
out=$(printf '. %q\necho "fzf=$FZF_DEFAULT_OPTS_FILE"\necho "lg=$LG_CONFIG_FILE"\necho "bat=${BAT_THEME-unset}"\n' "$rc" | shell "$H")
check "bashrc: an account with no theme files takes Sunset's shipped ones" \
    has "$out" "fzf=$work/shipped/fzf-theme" "lg=$work/shipped/lazygit-theme.yml"
check "bashrc: ... and bat is left as it is" has "$out" "bat=unset"
fzf_ok() { as "$H" env FZF_DEFAULT_OPTS_FILE="$work/shipped/fzf-theme" fzf --filter alpha <<<$'alpha\nbeta' | grep -qx alpha; }
check "bashrc: ... which fzf reads without an error" fzf_ok
# bat: the cache built in the background, then BAT_THEME.
home bash-bat night
rec=$H/.local/state/simurvan/bat-cache
tm=$H/.config/bat/themes/simurvan.tmTheme
out=$(printf '. %q\necho "first=${BAT_THEME-unset}"\nsleep 4\necho "later=${BAT_THEME-unset}"\n' "$rc" | shell "$H")
check "bashrc: bat's theme is not named before its cache holds it" has "$out" "first=unset"
check "bashrc: ... the cache was built in the background, and the next prompt names it" has "$out" "later=simurvan"
check "bashrc: ... recorded with bat's version" grep -qxF "$(bat --version)" "$rec"
bat_ok() { as "$H" env BAT_THEME=simurvan bat --color=always --paging=never "$work/sample.rs" 2>&1 >/dev/null | grep -q .; }
check "bashrc: ... and bat takes the theme without a warning" fails bat_ok
built=$(stat -c %Y -- "$H/.cache/bat/themes.bin")
out=$(printf '. %q\necho "bat=${BAT_THEME-unset}"\n' "$rc" | shell "$H")
sleep 2
check "bashrc: a new terminal with nothing changed builds nothing" test "$(stat -c %Y -- "$H/.cache/bat/themes.bin")" = "$built"
check "bashrc: ... and names the theme at once" has "$out" "bat=simurvan"
sleep 1.1
as "$H" "$BIN" theme apply --theme dawn >/dev/null 2>&1
out=$(printf '. %q\necho "during=${BAT_THEME-unset}"\nsleep 4\necho "after=${BAT_THEME-unset}"\n' "$rc" | shell "$H")
check "bashrc: a changed theme: bat keeps its theme while the cache is built again" has "$out" "during=simurvan"
check "bashrc: ... the cache was built again, with the new theme's file" \
    test "$(stat -c %Y -- "$H/.cache/bat/themes.bin")" -gt "$built" -a ! "$tm" -nt "$rec"
echo 'bat 0.0.1' >"$rec"
out=$(printf '. %q\necho "first=${BAT_THEME-unset}"\nsleep 4\necho "later=${BAT_THEME-unset}"\n' "$rc" | shell "$H")
check "bashrc: a cache another bat built is built again before the theme is named" \
    has "$out" "first=unset" "later=simurvan"

# ---- What the package ships
dest=$work/dest
check "stage.sh lays the package out" bash "$ROOT/packaging/stage.sh" "$dest" "$BIN" >"$work/stage.log" 2>&1
shipped_ok() {
    local t a
    for t in "${THEMES[@]}"; do
        for a in gtk4:gtk-4.css gtk3:gtk-3.css btop:simurvan.theme bat:simurvan.tmTheme fzf:fzf-theme lazygit:lazygit-theme.yml mpv:simurvan-theme.conf \
            imv:imv-config lazydocker:lazydocker.yml zed:zed.json qt:qt6ct.conf qutebrowser:qutebrowser.py; do
            cmp -s <("$BIN" theme render "${a%%:*}" --theme "$t") "$dest/usr/share/simurvan/themes/apps/$t/${a#*:}" || return 1
        done
    done
}
check "the package ships every app's file for all ten themes" shipped_ok
check "Chromium's new profiles start on the GTK theme" \
    "$PY" -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["extensions"]["theme"]["system_theme"] != 1)' "$dest/usr/lib/chromium/initial_preferences"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
