#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks
# The bar first (ADR 0333, alpha 3 item 7.2).
#
#  1. The sources, read as text: the surfaces that are not on the screen at
#     the start (the panels, the menu, the Themes and Fingerprint rooms, the
#     OSD, the notification cards, the drive and password asks) are made
#     only once the bar has drawn (Ui.restMade, latched, with a limit should
#     the bar never say so); the services that work unseen start with them;
#     the shell's own start touches only what the bar draws.
#  2. Live (BAR_START_LIVE=1 BIN; needs sway and qs): the real shell started
#     BAR_START_RUNS times (default 8) in a headless compositor. On every
#     start the rest is made after the bar's first frame, never before it:
#     an order, so it fails on a pull request too. Then the time, from the
#     shell's start to the bar's first frame, over the starts after the
#     first (which reads the files from the disk): the median within
#     BAR_START_BUDGET ms (default 1500) and the slowest within
#     BAR_START_WORST ms (default 2500), so a start is never fast one time
#     and slow the next. CI runs the time in the speed step, which only
#     warns on a pull request (ADR 0265), beside the menu's speed.
#
#   tests/bar_start_test.sh                 # 1
#   BAR_START_LIVE=1 tests/bar_start_test.sh target/debug/simurvan
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check NAME CMD...
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

S=$ROOT/shell/shell.qml
U=$ROOT/shell/services/Ui.qml
B=$ROOT/shell/bar/Bar.qml

# ---- 1. The sources
for comp in Panel Launcher PickerRooms FingerprintRoom; do
    check "$comp is made with the rest, after the bar" bash -c 'grep -B1 -xF "        $2 {}" "$1" | grep -qF "model: shellRoot.rest ? Quickshell.screens : []"' _ "$S" "$comp"
done
for comp in Osd Toasts DriveAsk; do
    check "$comp is made with the rest, after the bar" bash -c 'grep -B1 -xF "        $2 {}" "$1" | grep -qF "model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens"' _ "$S" "$comp"
done
check "PolkitAsk is made with the rest; the polkit agent itself registers from the start" bash -c 'grep -B1 -xF "        PolkitAsk {" "$1" | grep -qF "!shellRoot.rest" && grep -A2 -F "id: polkit" "$1" | grep -qF "active: shellRoot.polkitHere"' _ "$S"
check "the wallpaper, the bar and the rail are made from the start" bash -c 'for c in Wallpaper Bar Rail; do grep -B1 -xF "        $c {}" "$1" | grep -qF "shellRoot.rest" && exit 1; done; exit 0' _ "$S"
check "the rest: latched once the island and the rail are on every screen, after that frame, or after a limit" bash -c 'grep -qF "readonly property bool barDrawn: root.handoffSeen.island === true && root.handoffSeen.rail === true" "$1" && grep -qF "onRestDueChanged: if (root.restDue) Qt.callLater(root.makeRest)" "$1" && grep -qF "readonly property int restLimit: 3000" "$1" && grep -qF "running: !root.restMade && !root.coverUp" "$1"' _ "$U"
check "never in the cover's cross-fade: the rest waits for the desktop's cover to go" bash -c 'grep -qF "readonly property bool restDue: root.barDrawn && !root.coverUp" "$1" && grep -qF "onUpAtStartChanged: Ui.coverUp = upAtStart" "$2" && grep -qF "Ui.coverUp = root.upAtStart;" "$2" && grep -qF "readonly property bool upAtStart: phase === \"up\" || phase === \"revealing\"" "$2"' _ "$U" "$ROOT/shell/greeter/HandoffCover.qml"
check "the shell's start touches only what the bar draws; the unseen services start with the rest" python3 - "$S" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
start = re.search(r"\n    Component\.onCompleted: \{(.*?)\n    \}", t, re.S).group(1)
rest = re.search(r"\n    onRestChanged: if \(rest\) \{(.*?)\n    \}", t, re.S).group(1)
touched = lambda body: set(re.findall(r"^\s+([A-Z][A-Za-z]+)\.[a-zA-Z]+;", body, re.M))
assert touched(start) == {"Theme", "Status", "Layers", "Notifications"}, touched(start)
assert {"Menu", "ChargeOnce", "Net", "BtAgent", "Drives", "Portal", "Clipboard"} <= touched(rest), touched(rest)
PY
check "the bar says when its first frame is on the screen (SIMURVAN_PERF only)" grep -qF 'PerfProbe { name: "bar"; armed: true }' "$B"
check "the record is written and indexed, and the CHANGELOG says it" bash -c 'ls "$1"/docs/adr/0333-*.md >/dev/null 2>&1 && grep -qF "0333-" "$1/docs/adr/README.md" && grep -qF "ADR 0333" "$1/CHANGELOG.md"' _ "$ROOT"
check "run by CI: a host file of tests/run; the order in shell_live_test.sh, which fails a pull request too; the time in shell_live_speed_test.sh, which warns on one (ADR 0265)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/bar_start_test.sh) == *host* ]] && grep -qF "env BAR_START_LIVE=1 BAR_START_ORDER_ONLY=1 bash \"\$ROOT/tests/bar_start_test.sh\" \"\$BIN\"" "$1/tests/shell_live_test.sh" && grep -qF "BAR_START_LIVE=1 BAR_START_TIME_ONLY=1 bash \"\$ROOT/tests/bar_start_test.sh\" \"\$BIN\" || slow=1" "$1/tests/shell_live_speed_test.sh"' _ "$ROOT"

# ---- 2. Live
if [[ ${BAR_START_LIVE:-0} == 1 ]]; then
    BIN=$(realpath "${SIMURVAN_BIN:-${1:?BAR_START_LIVE needs the simurvan binary (SIMURVAN_BIN)}}")
    for t in sway qs; do command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }; done
    runs=${BAR_START_RUNS:-8}
    budget=${BAR_START_BUDGET:-1500}
    worst=${BAR_START_WORST:-2500}
    work=$(mktemp -d)
    qs=
    sway=
    trap 'kill "$qs" "$sway" 2>/dev/null; rm -rf -- "$work"' EXIT
    export XDG_RUNTIME_DIR=$work/run HOME=$work/home XDG_STATE_HOME=$work/state XDG_CONFIG_HOME=$work/home/.config
    install -d -m700 "$XDG_RUNTIME_DIR"
    mkdir -p "$XDG_CONFIG_HOME/simurvan" "$XDG_STATE_HOME" "$work/bin"
    ln -s "$BIN" "$work/bin/simurvan"
    export PATH=$work/bin:$PATH
    "$BIN" theme render quickshell --theme sunset --output "$XDG_CONFIG_HOME/simurvan/theme.json" || { echo "theme render failed"; exit 1; }
    printf 'output HEADLESS-1 resolution 1920x1080\n' >"$work/sway.conf"
    install -m755 "$(command -v sway)" "$work/sway"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$work/sway" --unsupported-gpu -c "$work/sway.conf" >"$work/sway.log" 2>&1 &
    sway=$!
    for _ in $(seq 1 50); do
        sock=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
        [[ -n $sock ]] && break
        sleep 0.2
    done
    [[ -n ${sock:-} ]] || { cat "$work/sway.log"; echo "sway did not start"; exit 1; }
    export WAYLAND_DISPLAY=${sock##*/}
    : >"$work/times"
    ordered=0
    for i in $(seq 1 "$runs"); do
        t0=$(date +%s%3N)
        SIMURVAN_PERF=1 QT_QPA_PLATFORM=wayland qs -p "${BAR_START_SHELL:-$ROOT/shell}" --no-duplicate >"$work/qs-$i.log" 2>&1 &
        qs=$!
        for _ in $(seq 1 100); do
            grep -qF "simurvan-rest: made" "$work/qs-$i.log" && break
            sleep 0.1
        done
        bar=$(grep -o 'simurvan-bar: drawn [0-9]*' "$work/qs-$i.log" | head -1 | awk '{ print $3 }')
        rest=$(grep -o 'simurvan-rest: made [0-9]*' "$work/qs-$i.log" | head -1 | awk '{ print $3 }')
        if [[ -n $bar && -n $rest && $rest -ge $bar ]]; then
            ordered=$((ordered + 1))
        fi
        [[ -n $bar ]] && echo "$i $((bar - t0))" >>"$work/times"
        kill "$qs" 2>/dev/null
        wait "$qs" 2>/dev/null
        qs=
        sleep 0.5
    done
    if [[ ${BAR_START_TIME_ONLY:-0} != 1 ]]; then
        check "on all $runs starts the bar drew first and the rest was made after it ($ordered)" test "$ordered" = "$runs"
    fi
    if [[ ${BAR_START_ORDER_ONLY:-0} != 1 ]]; then
        read -r n p50 slow all < <(python3 - "$work/times" <<'PY'
import sys
rows = [l.split() for l in open(sys.argv[1]) if l.strip()]
ms = sorted(int(t) for i, t in rows if int(i) > 1)
print(len(ms), ms[len(ms) // 2] if ms else -1, ms[-1] if ms else -1, ",".join(t for _, t in rows) or "-")
PY
)
        echo "bar start, ms from the shell's start to the bar's first frame: $all (the first reads the disk)"
        check "the bar drew on every start after the first ($n of $((runs - 1)))" test "$n" = "$((runs - 1))"
        check "the median start within ${budget} ms ($p50)" test "$p50" -ge 0 -a "$p50" -le "$budget"
        check "the slowest start within ${worst} ms ($slow)" test "$slow" -ge 0 -a "$slow" -le "$worst"
    fi
fi

echo "bar start: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
