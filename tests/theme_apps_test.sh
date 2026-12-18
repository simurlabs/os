#!/usr/bin/env bash
# ADR 0237: every app follows the theme. With the real simurvan binary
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
for c in "$PY" xvfb-run dbus-run-session btop bat fzf lazygit mpv git flock; do
    command -v "$c" >/dev/null 2>&1 || missing+=" $c"
done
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
    out=$(cd "$work" && term "$H" 2 q btop)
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
out=$(cd "$work" && term "$H" 2 q btop)
other=$(val "$work/apps-porcelain/.config/btop/themes/simurvan.theme" '^theme\[main_bg\]="(#[0-9A-Fa-f]{6})"')
check "planted: btop's colour check does not pass another theme's background" fails has "$out" "bg $other"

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
        for a in gtk4:gtk-4.css gtk3:gtk-3.css btop:simurvan.theme bat:simurvan.tmTheme fzf:fzf-theme lazygit:lazygit-theme.yml mpv:simurvan-theme.conf; do
            cmp -s <("$BIN" theme render "${a%%:*}" --theme "$t") "$dest/usr/share/simurvan/themes/apps/$t/${a#*:}" || return 1
        done
    done
}
check "the package ships every app's file for all ten themes" shipped_ok
check "Chromium's new profiles start on the GTK theme" \
    "$PY" -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["extensions"]["theme"]["system_theme"] != 1)' "$dest/usr/lib/chromium/initial_preferences"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
