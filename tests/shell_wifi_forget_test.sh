#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0304: a Wi-Fi row stays armed when the rows are made again. Under Qt
# itself (qmltestrunner, offscreen): the real WifiRow, its real components
# and WifiRows.js, wired as WifiPage wires them (the same lines, checked
# against the page first), with the shell's singletons stubbed. Delete arms
# the saved network in use; the list is then made again, as a new reading
# of the live signal makes it; the second Delete must forget that network.
# Needs bash, python3 and Qt 6's qmltestrunner (SIMURVAN_QMLTESTRUNNER).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PAGE="$ROOT/shell/panels/wifi/WifiPage.qml"

# The harness below repeats the page's wiring; it must be the page's own.
for line in 'property string armed: ""' \
    'armed: root.armed !== "" && modelData.ssid === root.armed' \
    'root.armed = modelData.ssid;' \
    'armedFor.restart();' \
    'onDisarm: root.armed = ""' \
    'onChosenChanged: if (root.chosen !== root.armed)'; do
    grep -qF -- "$line" "$PAGE" || { echo "FAIL the page no longer wires its rows as this test does: $line"; exit 1; }
done

RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "shell_wifi_forget_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/wifi-forget.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/panels/wifi" "$work/services" "$work/qs/services" "$work/qs/components"
# The row in its section folder and the shared components as `qs.components`,
# as the shell has them (ADR 0352).
cp "$ROOT/shell/panels/wifi/WifiRow.qml" "$work/panels/wifi/"
cp -r "$ROOT/shell/components/." "$work/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/qs/components/qmldir"
cp "$ROOT/shell/services/WifiRows.js" "$work/services/"

# The shell's singletons, as little as the row reads.
cat >"$work/qs/services/qmldir" <<'Q'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Status 1.0 Status.qml
singleton Format 1.0 Format.qml
singleton Ui 1.0 Ui.qml
singleton Portal 1.0 Portal.qml
Q
cat >"$work/qs/services/Theme.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#d9b66c"
    property color danger: "#d98364"
    property color dangerSoft: "#40d98364"
    property color text: "#eeeeee"
    property color subtext: "#bbbbbb"
    property color muted: "#888888"
    property color cursorEdge: "#55ffffff"
    property color cursorFill: "#22ffffff"
    property color glassEdge: "#22ffffff"
    property color glassHover: "#11ffffff"
    property color glassPressed: "#22ffffff"
    property color glassSheen: "#08ffffff"
    property int glassIn: 0
    property int glassOut: 0
    property int radiusSmall: 6
    property bool rounded: false
    property int radiusPill: 0
    property bool reducedMotion: true
    property string font: "sans"
}
Q
cat >"$work/qs/services/Appearance.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; function glassy(c) { return c } }
Q
cat >"$work/qs/services/Status.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject {
    property string wifiBusy: ""
    property var forgotten: []
    function forget(ssid) { forgotten = forgotten.concat([ssid]); }
    function connect(ssid) {}
}
Q
cat >"$work/qs/services/Format.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject { function security(n) { return ""; } }
Q
# Sign-in pages (ADR 0331): no network here asks for one.
cat >"$work/qs/services/Portal.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject {
    property bool needsSignIn: false
    function open() {}
}
Q
cat >"$work/qs/services/Ui.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: true
    function key(event, letters) { const k = event.key; if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown].indexOf(k) >= 0 || letters === true && [Qt.Key_H, Qt.Key_J, Qt.Key_K, Qt.Key_L].indexOf(k) >= 0) keysShown = true; }
    function pointerMoved(p) {}
    property bool wifiEnterprise: false
    property string wifiTarget: ""
}
Q

cat >"$work/panels/wifi/tst_forget.qml" <<'QML'
import QtQuick
import QtTest
import qs.services
import qs.components

Item {
    id: root
    width: 440
    height: 300
    // As WifiPage: the chosen network and the armed one, by name.
    property string chosen: ""
    property string armed: ""
    onChosenChanged: if (root.chosen !== root.armed)
        root.armed = ""
    // Not `disarm`: inside a row that name is the row's own signal.
    Timer {
        id: armedFor
        interval: 3000
        onTriggered: root.armed = ""
    }
    property var listed: []
    function reading(signal) {
        return [
            { ssid: "Home", active: true, known: true, security: "psk", signal: signal },
            { ssid: "Office", active: false, known: true, security: "psk", signal: 40 }
        ];
    }
    // As WifiPage.refind: the chosen network found again by its name.
    function refind() {
        for (let i = 0; i < rows.count; i++) {
            const it = rows.itemAt(i);
            if (it && it.net && it.net.ssid === root.chosen) {
                it.forceActiveFocus();
                return it;
            }
        }
        return null;
    }
    Column {
        width: parent.width
        Repeater {
            id: rows
            model: root.listed
            WifiRow {
                required property var modelData
                required property int index
                width: 440
                net: modelData
                number: index + 1
                armed: root.armed !== "" && modelData.ssid === root.armed
                onArm: {
                    root.armed = modelData.ssid;
                    armedFor.restart();
                }
                onDisarm: root.armed = ""
                onActiveFocusChanged: if (activeFocus)
                    root.chosen = modelData.ssid
            }
        }
    }

    TestCase {
        name: "WifiForget"
        when: windowShown

        function init() {
            Status.forgotten = [];
            root.armed = "";
            root.chosen = "";
            root.listed = root.reading(80);
            rows.itemAt(0).forceActiveFocus();
        }
        function test_the_second_delete_forgets_after_the_rows_are_made_again() {
            const first = rows.itemAt(0);
            keyClick(Qt.Key_Delete);
            verify(first.armed, "the first Delete arms the row");
            compare(Status.forgotten.length, 0, "and forgets nothing");
            root.listed = root.reading(81); // a new reading of the live signal
            const again = root.refind();
            verify(again !== null && again !== first, "the rows were made again");
            verify(again.armed, "the row made again is still armed");
            keyClick(Qt.Key_Delete);
            compare(Status.forgotten, ["Home"], "the second Delete forgets it");
            verify(!again.armed);
        }
        function test_escape_and_another_row_disarm() {
            keyClick(Qt.Key_Delete);
            verify(rows.itemAt(0).armed);
            keyClick(Qt.Key_Escape);
            verify(!rows.itemAt(0).armed, "Escape disarms");
            keyClick(Qt.Key_Delete);
            rows.itemAt(1).forceActiveFocus();
            verify(!rows.itemAt(0).armed, "choosing another row disarms");
            keyClick(Qt.Key_Delete);
            compare(Status.forgotten.length, 0, "a first Delete on the other row forgets nothing");
        }
        function test_three_seconds_disarm() {
            armedFor.interval = 50; // the page's 3000, shortened for the test
            keyClick(Qt.Key_Delete);
            verify(rows.itemAt(0).armed);
            verify(armedFor.running, "arming starts the page's timer");
            tryVerify(() => !rows.itemAt(0).armed, 1000, "it is not armed after its time");
            armedFor.interval = 3000;
        }
    }
}
QML
out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -input "$work/panels/wifi/tst_forget.qml" -import "$work" 2>&1)
rc=$?
printf '%s\n' "$out" | tail -n 14
# A script error in the wiring (a name that means something else inside
# the row) fails the test even when the checks happen to pass.
if printf '%s\n' "$out" | grep -qE "TypeError|ReferenceError"; then
    printf '%s\n' "$out" | grep -E "TypeError|ReferenceError" | head -n 5
    echo "FAIL a script error in the rows' wiring"
    exit 1
fi
exit "$rc"
