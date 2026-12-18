#!/usr/bin/env bash
# The login screen (ADR 0014) in a real Wayland compositor without a
# screen: sway on its headless backend with software rendering. The greeter
# must load without QML errors and draw; its picture is kept.
#
#   tests/greeter_shot.sh SIMURVAN_BINARY OUT.png
#
# Needs sway, grim, quickshell and the fonts (iso/fetch-fonts.sh); runs as
# any user (CI: the archlinux container, as root). With no greetd it shows
# the screen as it is before a password is typed.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${1:?simurvan binary}
OUT=${2:?OUT.png}
die() { printf 'greeter_shot: %s\n' "$*" >&2; exit 1; }

# The greeter lists the people who can log in (shell/greeter/People.js:
# regular uids, 1000-59999 and systemd-homed's 60001-60513, with a login
# shell); a bare container has none, so give it the one an install has.
if ((EUID == 0)) && ! awk -F: '($3 >= 1000 && $3 <= 59999 || $3 >= 60001 && $3 <= 60513) && $7 !~ /(^|\/)(nologin|false)$/ { f = 1 } END { exit !f }' /etc/passwd; then
    useradd -m -c Saman -s /bin/bash saman
fi

work=$(mktemp -d)
qs=
export XDG_RUNTIME_DIR=$work/run HOME=$work/home
install -d -m700 "$XDG_RUNTIME_DIR"
mkdir -p "$HOME/.config/simurvan"
# The theme as the system ships it (the greeter has no user theme).
"$BIN" theme render quickshell --theme porcelain --output "$HOME/.config/simurvan/theme.json" || die "theme render failed"

printf 'output HEADLESS-1 resolution 1920x1080\n' >"$work/sway.conf"
# Arch's sway carries file capabilities (cap_sys_nice), which a container
# refuses to exec ("Operation not permitted"); a plain copy has none.
install -m755 "$(command -v sway)" "$work/sway"
WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
    "$work/sway" --unsupported-gpu -c "$work/sway.conf" >"$work/sway.log" 2>&1 &
sway=$!
trap 'kill "$qs" "$sway" 2>/dev/null; rm -rf -- "$work"' EXIT
for _ in $(seq 1 50); do
    sock=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
    [[ -n $sock ]] && break
    sleep 0.2
done
[[ -n ${sock:-} ]] || { cat "$work/sway.log"; die "sway did not start"; }
export WAYLAND_DISPLAY=${sock##*/}

QT_QPA_PLATFORM=wayland qs -p "$ROOT/shell/greeter.qml" --no-duplicate >"$work/qs.log" 2>&1 &
qs=$!
sleep 8   # load, fade in
kill -0 "$qs" 2>/dev/null || { cat "$work/qs.log"; die "the greeter exited"; }
grim -o HEADLESS-1 "$OUT" || { cat "$work/sway.log"; die "grim failed"; }
cat "$work/qs.log"
if grep -Ei 'failed to load|is not a type|not installed|ReferenceError|TypeError|SyntaxError|Cannot assign|Unable to assign' "$work/qs.log"; then
    die "the greeter has QML errors"
fi
echo "greeter_shot: ok, $OUT"
