#!/usr/bin/env bash
# A panel page finds the widgets beside it, every time (ADR 0359).
#
# The panel builds its page from a URL (Panel.qml's Loader, ADR 0352), so
# Quickshell never scans a panel section's folder and writes no qmldir for
# it. The page's own folder (its implicit import) was then resolved with
# no listing at all, and which sibling resolved was chance: on main from
# a23bbbe7 to 853422c5 the Wi-Fi page failed on every push, a different
# widget each run ("SignInCard is not a type", then BandChoice, then
# WifiRow), so CI failed and the Packages workflow, which runs only after
# a green CI on main, built nothing.
#
#  1. The files (always): every panel section folder (a section.json under
#     shell/panels/) ships a qmldir naming its module (qs.panels.<name>)
#     and every type in the folder, each by its own file, singletons as
#     singletons, nothing else; the package installs shell/ whole, so the
#     qmldir files reach the machine; CI holds the menu's QML error check
#     on pull requests too (it once rode inside a timing step that a pull
#     request lets fail, which is how this reached main).
#  2. Live (SECTION_TYPES_LIVE=1, needs quickshell and sway): a copy of
#     the shell whose panels/ holds a probe that builds every page in
#     Ui.pages exactly as Panel.qml does (Qt.resolvedUrl from panels/),
#     in a headless sway as on a machine (a page may open a layer-shell
#     window of its own, which offscreen Qt cannot: the Display page's
#     overlay), started SECTION_TYPES_RUNS times (3): every page must be
#     Ready and the log must have no "is not a type" from a panel.
#
#   tests/shell_section_types_test.sh
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}
PASS=0 FAIL=0
ok() { # ok NAME CONDITION-EXIT-STATUS
    if [[ $2 == 0 ]]; then PASS=$((PASS + 1)); echo "ok   $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi
}

# ---- 1. The files
python3 - "$ROOT" <<'PY'
import glob, os, re, sys
root = sys.argv[1]
shell = os.path.join(root, "shell")
fails = []
passed = 0
def ok(name, cond):
    global passed
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed += 1
    else:
        fails.append(name)
sections = sorted(os.path.dirname(f) for f in glob.glob(os.path.join(shell, "panels", "*", "section.json")))
ok("there are panel sections to check (%d)" % len(sections), len(sections) >= 16)
for d in sections:
    name = os.path.basename(d)
    q = os.path.join(d, "qmldir")
    if not os.path.isfile(q):
        ok("panels/%s/ ships a qmldir" % name, False)
        continue
    lines = [l.strip() for l in open(q, encoding="utf-8").read().splitlines()]
    lines = [l for l in lines if l and not l.startswith("#")]
    ok("panels/%s/qmldir names its module qs.panels.%s first" % (name, name),
       bool(lines) and lines[0] == "module qs.panels.%s" % name)
    want = {}
    for f in sorted(os.listdir(d)):
        if f.endswith(".qml") and f[:1].isupper():
            text = open(os.path.join(d, f), encoding="utf-8", errors="replace").read()
            single = re.search(r"(?m)^\s*pragma\s+Singleton\s*$", text) is not None
            want[f[:-4]] = (f, single)
    got = {}
    bad = []
    for l in lines[1:]:
        m = re.fullmatch(r"(singleton\s+)?([A-Z]\w*)\s+1\.0\s+(\S+\.qml)", l)
        if not m:
            bad.append(l)
            continue
        got[m.group(2)] = (m.group(3), m.group(1) is not None)
    ok("panels/%s/qmldir has only type lines (%s)" % (name, bad), not bad)
    ok("panels/%s/qmldir lists every type in the folder, each by its own file (%s)" % (name, sorted(want)),
       got == want)
stage = open(os.path.join(root, "packaging", "stage.sh"), encoding="utf-8").read()
ok("the package installs shell/ whole, its qmldir files with it", 'cp -r -- "$ROOT/shell" "$share/shell"' in stage)
ci = open(os.path.join(root, ".github", "workflows", "ci.yml"), encoding="utf-8").read()
speed = ci[ci.index("name: The menu's and the bar's speed"):]
speed_step = speed[:speed.index("      - name:", 10)]
gate = re.search(r"      - name: The menu and the panels ran without QML errors[^\n]*\n(.*?)(?=\n      - |\n  \w)", ci, re.S)
ok("the speed step writes the QML errors it saw for the next step", "MENU_PERF_QML_ERRORS" in speed_step)
ok("a step of its own holds the QML errors, on pull requests too",
   gate is not None and "continue-on-error" not in gate.group(1) and "MENU_PERF_QML_ERRORS" in gate.group(1))
ok("CI runs this test's files part (a host file of tests/run)", "--lane host" in ci and "\n# simurvan:lane " not in open(os.path.join(root, "tests", "shell_section_types_test.sh"), encoding="utf-8").read())
ok("CI runs this test live, under Quickshell", "SECTION_TYPES_LIVE=1 bash tests/shell_section_types_test.sh" in ci)
print("files: %d passed, %d failed" % (passed, len(fails)))
sys.exit(1 if fails else 0)
PY
ok "the files: a qmldir in every panel section, and CI gates the errors" $?

# ---- 2. Live
if [[ ${SECTION_TYPES_LIVE:-0} == 1 ]]; then
    for t in qs sway; do command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }; done
    work=$(mktemp -d)
    qs=""
    sway=""
    trap 'kill "$qs" "$sway" 2>/dev/null; rm -rf -- "$work"' EXIT
    export XDG_RUNTIME_DIR=$work/run
    install -d -m700 "$XDG_RUNTIME_DIR"
    printf 'output HEADLESS-1 resolution 1920x1080\n' >"$work/sway.conf"
    # A copy without the file capabilities Arch's sway carries
    # (cap_sys_nice): a container refuses to run it with them ("Operation
    # not permitted"), as tests/menu_perf_test.sh found.
    install -m755 "$(command -v sway)" "$work/sway"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$work/sway" --unsupported-gpu -c "$work/sway.conf" >"$work/sway.log" 2>&1 &
    sway=$!
    sock=
    for _ in $(seq 1 50); do
        sock=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
        [[ -n $sock ]] && break
        sleep 0.2
    done
    [[ -n $sock ]] || { cat "$work/sway.log"; echo "sway did not start"; exit 1; }
    export WAYLAND_DISPLAY=${sock##*/}
    cp -r -- "$ROOT/shell" "$work/shell"
    pages=$(sed -n 's/.*readonly property var pages: \[\(.*\)\]$/\1/p' "$ROOT/shell/services/Ui.qml")
    [[ -n $pages ]] || { echo "cannot read Ui.pages"; exit 1; }
    # The probe sits in panels/, as Panel.qml does, and builds each page by
    # the same URL: Qt.resolvedUrl(<page>/<Page>Page.qml).
    cat >"$work/shell/panels/SectionProbe.qml" <<QML
import QtQuick

Item {
    id: probe
    readonly property var pages: [$pages]
    property int at: 0
    function file(p) {
        return p + "/" + p.charAt(0).toUpperCase() + p.slice(1) + "Page.qml";
    }
    Loader {
        id: page
        width: 400
        source: probe.at < probe.pages.length ? Qt.resolvedUrl(probe.file(probe.pages[probe.at])) : ""
    }
    // One page at a time: once it is built (or refused), say so and go on.
    Timer {
        interval: 250
        repeat: true
        running: probe.at < probe.pages.length
        onTriggered: {
            if (page.status === Loader.Loading)
                return;
            const p = probe.pages[probe.at];
            if (page.status === Loader.Ready)
                console.log("section-probe: " + p + " ready");
            else
                console.log("section-probe: " + p + " error: " + Qt.createComponent(Qt.resolvedUrl(probe.file(p))).errorString().replace(/\n/g, " | "));
            probe.at++;
            if (probe.at >= probe.pages.length)
                console.log("section-probe: done");
        }
    }
}
QML
    cat >"$work/shell/shell.qml" <<'QML'
import Quickshell
import QtQuick
import qs.panels

ShellRoot {
    FloatingWindow {
        implicitWidth: 400
        implicitHeight: 600
        SectionProbe {
            anchors.fill: parent
        }
    }
}
QML
    npages=$(tr ',' '\n' <<<"$pages" | grep -c '"')
    for run in $(seq 1 "${SECTION_TYPES_RUNS:-3}"); do
        export HOME=$work/home-$run XDG_STATE_HOME=$work/state-$run
        mkdir -p "$HOME" "$XDG_STATE_HOME"
        log=$work/qs-$run.log
        QT_QPA_PLATFORM=wayland QT_QUICK_BACKEND=software qs -p "$work/shell" --no-duplicate >"$log" 2>&1 &
        qs=$!
        for _ in $(seq 1 150); do
            grep -q 'section-probe: done' "$log" && break
            kill -0 "$qs" 2>/dev/null || break
            sleep 0.2
        done
        kill "$qs" 2>/dev/null
        wait "$qs" 2>/dev/null
        qs=
        ready=$(grep -c 'section-probe: [a-z]* ready' "$log")
        if grep -q 'section-probe: done' "$log" && [[ $ready == "$npages" ]]; then
            ok "run $run: every panel page built Ready ($ready of $npages)" 0
        else
            grep -E 'section-probe|ERROR|is not a type' "$log" | head -40
            ok "run $run: every panel page built Ready ($ready of $npages)" 1
        fi
        if grep -E 'is not a type|not installed|failed to load' "$log" | grep -E 'panels/'; then
            ok "run $run: no panel page lost a type (is not a type)" 1
        else
            ok "run $run: no panel page lost a type (is not a type)" 0
        fi
    done
fi

echo "section types: $PASS passed, $FAIL failed"
((FAIL == 0))
