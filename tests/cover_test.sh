#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0079: the desktop's cover's first frame is a picture the login
# screen made of it, and it is the same picture, pixel for pixel. Drawn
# for real: Qt's own `qml` runtime in sway's headless backend (no screen),
# with the shell's own components (shell/greeter/CoverGrab.qml, the login
# screen's maker; CoverFace.qml, the cover on one screen; CoverScene.qml,
# the picture drawn), each screen taken with grim and compared byte for
# byte (tolerance 0):
#   - the cover from the pictures == the cover drawn, track partly and
#     wholly filled, at 1280x800, 1920x1080 and 1280x800 at ratio 2;
#   - the picture itself == the cover drawn with its track empty;
#   - nothing of the picture is drawn while it is made (an empty screen);
#   - a strip that is not whole, a picture for another size, no picture:
#     the cover is drawn, the same picture.
#
#   tests/cover_test.sh
#
# Needs sway, grim and Qt 6 (qml, Qt Quick, Wayland, SVG); python3. CI: the
# Arch job, after the login screen's headless shot.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
QML=${SIMURVAN_QML:-/usr/lib/qt6/bin/qml}
PASS=0 FAIL=0
die() { printf 'cover_test: %s\n' "$*" >&2; exit 1; }
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
for c in sway grim python3 "$QML"; do
    command -v "$c" >/dev/null || die "missing: $c"
done

work=$(mktemp -d "${TMPDIR:-/tmp}/cover-test.XXXXXX")
sway_pid=
cleanup() { [[ -n $sway_pid ]] && kill "$sway_pid" 2>/dev/null; rm -rf -- "$work"; }
trap cleanup EXIT
# Arch's sway carries file capabilities (cap_sys_nice), which a container
# refuses to exec; a plain copy has none (as tests/greeter_shot.sh).
install -m755 "$(command -v sway)" "$work/sway"

# The harness: one window over the whole output, with the shell's own
# components in it. MODE grab: CoverGrab makes the pictures once the
# window's first frame is on the screen (as the login screen does) and
# prints where; MODE face: CoverFace with the pictures looked for (FOUND)
# or not, the track filled to P.
cat >"$work/harness.qml" <<EOF
import QtQuick
import QtQuick.Window
import "file://$ROOT/shell/greeter"

Window {
    id: w
    visible: true
    visibility: Window.FullScreen
    color: "transparent"
    readonly property string mode: Qt.application.arguments[Qt.application.arguments.length - 4]
    readonly property string dir: Qt.application.arguments[Qt.application.arguments.length - 3]
    readonly property bool found: Qt.application.arguments[Qt.application.arguments.length - 2] === "1"
    readonly property real fill: parseFloat(Qt.application.arguments[Qt.application.arguments.length - 1])
    property bool drawn: false
    onFrameSwapped: drawn = true

    Loader {
        active: w.mode === "grab" && w.drawn
        anchors.fill: parent
        sourceComponent: CoverGrab {
            dir: w.dir
            screenWidth: w.Screen.width
            screenHeight: w.Screen.height
            ratio: Screen.devicePixelRatio
            motion: 0
            onMade: (ok, parts, finals) => console.log("MADE " + ok + " " + parts.join(" ") + " " + finals.join(" "))
        }
    }
    CoverFace {
        id: face
        visible: w.mode === "face"
        anchors.fill: parent
        screenWidth: w.Screen.width
        screenHeight: w.Screen.height
        ratio: Screen.devicePixelRatio
        dir: w.dir
        found: w.found
        decided: true
        progress: w.fill
        motion: 0
    }
    Timer {
        interval: 1500
        running: true
        onTriggered: console.log("STATE size=" + w.width + "x" + w.height + " ratio=" + face.ratio + " shown=" + face.shown)
    }
}
EOF

# run OUTPUT SCALE MODE DIR FOUND FILL SHOT: one window, its screen in SHOT
# (PPM), what it printed in SHOT.log.
run() {
    local res=$1 scale=$2 mode=$3 dir=$4 found=$5 fill=$6 shot=$7 rt sock='' qpid
    rt=$work/run.$RANDOM
    install -d -m700 "$rt"
    printf 'output HEADLESS-1 resolution %s scale %s\ndefault_border none\n' "$res" "$scale" >"$rt/sway.conf"
    XDG_RUNTIME_DIR=$rt WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$work/sway" --unsupported-gpu -c "$rt/sway.conf" >"$rt/sway.log" 2>&1 &
    sway_pid=$!
    for _ in $(seq 1 50); do
        sock=$(find "$rt" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
        [[ -n $sock ]] && break
        sleep 0.2
    done
    [[ -n $sock ]] || { cat "$rt/sway.log"; die "sway did not start"; }
    # QT_FORCE_STDERR_LOGGING: what the window says (console.log, QML
    # errors) is read from its stderr. Arch's Qt is built with journald
    # (qt6-base PKGBUILD: -DFEATURE_journald=ON), and Qt sends every message
    # to the journal instead whenever the process has no controlling tty
    # (qlogging.cpp, shouldLogToStderr), as in a CI step: the log was empty.
    XDG_RUNTIME_DIR=$rt WAYLAND_DISPLAY=${sock##*/} QT_QPA_PLATFORM=wayland QT_FORCE_STDERR_LOGGING=1 \
        "$QML" "$work/harness.qml" -- "$mode" "$dir" "$found" "$fill" >"$shot.log" 2>&1 &
    qpid=$!
    # Up to 10 s for what it says, then a moment for its last frame.
    for _ in $(seq 1 50); do
        grep -q '^qml: STATE' "$shot.log" && { [[ $mode != grab ]] || grep -q '^qml: MADE' "$shot.log"; } && break
        sleep 0.2
    done
    sleep 0.5
    XDG_RUNTIME_DIR=$rt WAYLAND_DISPLAY=${sock##*/} grim -t ppm -o HEADLESS-1 "$shot" || { cat "$rt/sway.log" "$shot.log"; die "grim failed"; }
    kill "$qpid" "$sway_pid" 2>/dev/null
    wait "$qpid" "$sway_pid" 2>/dev/null
    sway_pid=
    # A window that said nothing fails every check that reads it; show what
    # it and sway said, once, so the reason is in the log.
    if ! grep -q '^qml: STATE' "$shot.log" && [[ -z ${told:-} ]]; then
        told=1
        printf 'cover_test: %s said nothing; its log, then sway'"'"'s:\n' "${shot##*/}"
        head -n 40 "$shot.log"
        head -n 40 "$rt/sway.log"
    fi
    if grep -Ei 'failed to load|is not a type|not installed|ReferenceError|TypeError|SyntaxError|Cannot assign|Unable to assign|Cannot open' "$shot.log"; then
        FAIL=$((FAIL + 1)); printf 'FAIL QML errors in %s\n' "${shot##*/}"
    fi
}

# The pixels of a PPM (P6, maxval 255), whatever its header's spacing.
pixels() {
    python3 - "$1" <<'PY'
import re, sys
d = open(sys.argv[1], "rb").read()
m = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\s", d)
assert m, "not a P6 PPM: " + sys.argv[1]
w, h = int(m.group(1)), int(m.group(2))
px = d[m.end():]
assert len(px) == w * h * 3, "short: " + sys.argv[1]
sys.stdout.write("%dx%d %s\n" % (w, h, __import__("hashlib").sha256(px).hexdigest()))
PY
}
same() { [[ -n $(pixels "$1") && $(pixels "$1") == "$(pixels "$2")" ]]; }
says() { grep -q "^qml: STATE .*$2" "$1.log"; }
# Not one pixel but the night: nothing of the picture was drawn.
blank() {
    python3 - "$1" <<'PY'
import re, sys
d = open(sys.argv[1], "rb").read()
m = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\s", d)
px = d[m.end():]
sys.exit(0 if len(set(px[i:i + 3] for i in range(0, len(px), 3))) == 1 else 1)
PY
}

# named PICTURE STRIP LOGICAL RATIO: both there, named for that screen.
named() {
    [[ -s $1 && -s $2 && ${1##*/} == cover-$3-s$4-*.ppm && ${2##*/} == strip-$3-s$4-*.ppm ]]
}

# The output's size, its scale, and the screen Qt is given (logical).
for case in "1280x800 1 1280x800" "1920x1080 1 1920x1080" "2560x1600 2 1280x800"; do
    read -r res scale logical <<<"$case"
    tag=${res}s$scale
    d=$work/cover-$tag
    mkdir -p "$d"
    run "$res" "$scale" grab "$d" 0 0 "$work/$tag-grab.ppm"
    made=$(sed -n 's/^qml: MADE true //p' "$work/$tag-grab.ppm.log")
    check "$tag: the login screen's maker writes both pictures" test -n "$made"
    read -r part_pic part_strip pic strip <<<"$made"
    # Greeter.qml renames them, the cover first, the strip last.
    mv -f -- "$part_pic" "$pic" 2>/dev/null && mv -f -- "$part_strip" "$strip" 2>/dev/null
    check "$tag: ... named for this screen's size, ratio and art" named "$pic" "$strip" "$logical" "$scale"
    check "$tag: nothing of the picture is drawn while it is made" blank "$work/$tag-grab.ppm"

    for fill in 0 0.6 1; do
        run "$res" "$scale" face "$d" 0 "$fill" "$work/$tag-drawn-$fill.ppm"
        run "$res" "$scale" face "$d" 1 "$fill" "$work/$tag-picture-$fill.ppm"
        check "$tag fill $fill: without the pictures the cover is drawn" says "$work/$tag-drawn-$fill.ppm" "shown=false"
        check "$tag fill $fill: with them it shows them" says "$work/$tag-picture-$fill.ppm" "shown=true"
        check "$tag fill $fill: the same pixels (tolerance 0)" same "$work/$tag-drawn-$fill.ppm" "$work/$tag-picture-$fill.ppm"
    done
    check "$tag: the picture is the cover drawn with its track empty, pixel for pixel" same "$pic" "$work/$tag-drawn-0.ppm"

    # Refused, and drawn instead: a strip that is not whole ...
    cp -- "$strip" "$work/strip.keep"
    head -c 20 "$work/strip.keep" >"$strip"
    run "$res" "$scale" face "$d" 1 0.6 "$work/$tag-short.ppm"
    check "$tag: a strip that is not whole is refused" says "$work/$tag-short.ppm" "shown=false"
    check "$tag: ... and the cover drawn is the same picture" same "$work/$tag-drawn-0.6.ppm" "$work/$tag-short.ppm"
    cp -- "$work/strip.keep" "$strip"
done

# ... and a picture made for another screen, under this screen's name.
a=$(find "$work/cover-1280x800s1" -name 'cover-*.ppm' -print -quit)
b=$(find "$work/cover-1920x1080s1" -name 'cover-*.ppm' -print -quit)
cp -- "$b" "$a"
run 1280x800 1 face "$work/cover-1280x800s1" 1 0.6 "$work/wrong-size.ppm"
check "a picture of another size is refused" says "$work/wrong-size.ppm" "shown=false"
check "... and the cover drawn is the same picture" same "$work/1280x800s1-drawn-0.6.ppm" "$work/wrong-size.ppm"

echo "cover: $PASS passed, $FAIL failed"
((FAIL == 0))
