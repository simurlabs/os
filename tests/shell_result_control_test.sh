#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0306 (Greptile on #363): a control in the menu's search results works
# the control only, and leaves the keys in the search field. Under Qt itself
# (qmltestrunner, offscreen): the real Toggle and Segmented, set as
# ResultControl sets them, in a row with the Launcher's own tap handler (the
# same lines, checked against the Launcher first) beside a search field that
# has the keys.
#  1. A click on a result's switch flips it once and never runs the row's
#     entry; the search field keeps the keys, so typing goes on and Escape
#     still reaches the menu.
#  2. A click on a power-mode option chooses it, the same way.
#  3. A tap on a volume result's speaker mutes it and one on its groove
#     moves it, never running the entry (the speaker is a tap handler,
#     which the row's handler sees too); a click beside a control runs it.
#  4. Everywhere else a switch and a choice still take focus on a click.
# Needs bash and Qt 6's qmltestrunner (SIMURVAN_QMLTESTRUNNER).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LAUNCHER="$ROOT/shell/launcher/Launcher.qml"
RC="$ROOT/shell/components/ResultControl.qml"

# The harness below repeats the Launcher's and ResultControl's wiring; it
# must be theirs.
for line in 'const p = live.mapFromItem(rowTap.parent, eventPoint.position.x, eventPoint.position.y);' \
    'if (MenuText.rowTapActs(live.visible, p.x, p.y, live.width, live.height))' \
    'win.enter(row.modelData);'; do
    grep -qF -- "$line" "$LAUNCHER" || { echo "FAIL the Launcher no longer wires its rows as this test does: $line"; exit 1; }
done
[[ $(grep -c 'takesFocus: false' "$RC") -eq 2 ]] || { echo "FAIL ResultControl no longer keeps the keys away from both its switch and its choice"; exit 1; }

RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "shell_result_control_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/result-control.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/components" "$work/services" "$work/qs/services"
cp "$ROOT"/shell/components/*.qml "$ROOT"/shell/components/*.js "$work/components/"
cp "$ROOT/shell/services/MenuText.js" "$work/services/"

cat >"$work/qs/services/qmldir" <<'Q'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
Q
cat >"$work/qs/services/Theme.qml" <<'Q'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#d9b66c"
    property color accentInk: "#1a1d24"
    property color accentSoft: "#40d9b66c"
    property color base: "#1a1d24"
    property color raised: "#22262e"
    property color border: "#33ffffff"
    property color text: "#eeeeee"
    property color subtext: "#bbbbbb"
    property color muted: "#888888"
    property color glassEdge: "#22ffffff"
    property color glassHover: "#11ffffff"
    property bool dark: true
    property int motion: 0
    property int motionFast: 0
    property int curve: Easing.OutCubic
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

cat >"$work/components/tst_result_control.qml" <<'QML'
import QtQuick
import QtTest
import qs.services
import "../services/MenuText.js" as MenuText

Item {
    id: root
    width: 600
    height: 260
    property int entered: 0
    property int flipped: 0
    property string mode: "balanced"
    property bool escaped: false
    property bool mutedNow: false
    property int moves: 0

    // The menu's search field, which has the keys.
    TextInput {
        id: field
        width: 300
        height: 30
        focus: true
        Keys.onEscapePressed: root.escaped = true
    }
    // A result row as the Launcher draws it: its live control at the right,
    // its tap handler over the whole row.
    Item {
        id: row
        y: 40
        width: 600
        height: 48
        readonly property var modelData: ({ id: "panel:wifi" })
        Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            Item {
                id: live
                width: sw.width
                height: 32
                visible: true
                Toggle {
                    id: sw
                    anchors.verticalCenter: parent.verticalCenter
                    takesFocus: false
                    on: root.flipped % 2 === 1
                    label: "Wi-Fi"
                    onToggled: root.flipped++
                }
            }
        }
        TapHandler {
            id: rowTap
            onTapped: eventPoint => {
                const p = live.mapFromItem(rowTap.parent, eventPoint.position.x, eventPoint.position.y);
                if (MenuText.rowTapActs(live.visible, p.x, p.y, live.width, live.height))
                    root.entered++;
            }
        }
    }
    // A volume result: the slider's speaker is a tap handler, which the
    // row's handler sees too.
    Item {
        id: row2
        x: 0
        y: 200
        width: 600
        height: 48
        Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            Item {
                id: live2
                width: 236
                height: 32
                visible: true
                LineSlider {
                    id: vol
                    width: 190
                    anchors.verticalCenter: parent.verticalCenter
                    value: 0.5
                    muted: root.mutedNow
                    onIconPressed: root.mutedNow = !root.mutedNow
                    onMoved: v => root.moves++
                }
            }
        }
        TapHandler {
            id: rowTap2
            onTapped: eventPoint => {
                const p = live2.mapFromItem(rowTap2.parent, eventPoint.position.x, eventPoint.position.y);
                if (MenuText.rowTapActs(live2.visible, p.x, p.y, live2.width, live2.height))
                    root.entered++;
            }
        }
    }
    Segmented {
        id: modes
        y: 100
        width: 360
        implicitHeight: 32
        takesFocus: false
        label: "Power mode"
        options: [{ id: "power-saver", label: "Saver" }, { id: "balanced", label: "Balanced" }, { id: "performance", label: "Performance" }]
        current: root.mode
        onChosen: id => root.mode = id
    }
    // A switch and a choice as every panel has them.
    Toggle {
        id: plain
        x: 400
        y: 150
        label: "Night light"
    }
    Segmented {
        id: plainModes
        x: 0
        y: 150
        width: 240
        implicitHeight: 32
        label: "Scale"
        options: [{ id: "a", label: "A" }, { id: "b", label: "B" }]
        current: "a"
    }

    TestCase {
        name: "ResultControl"
        when: windowShown

        function init() {
            root.entered = 0;
            root.flipped = 0;
            root.escaped = false;
            root.mode = "balanced";
            root.mutedNow = false;
            root.moves = 0;
            field.text = "";
            field.forceActiveFocus();
        }
        function test_a_click_on_a_switch_flips_it_once_and_keeps_the_keys() {
            mouseClick(sw);
            compare(root.flipped, 1, "the switch flips once");
            compare(root.entered, 0, "the row's entry is not run");
            verify(field.activeFocus, "the search field keeps the keys");
            keyClick(Qt.Key_W);
            compare(field.text, "w", "typing goes on into the search");
            keyClick(Qt.Key_Escape);
            verify(root.escaped, "Escape still reaches the menu");
        }
        function test_a_click_on_a_mode_chooses_it_and_keeps_the_keys() {
            mouseClick(modes, modes.width - 20, modes.height / 2);
            compare(root.mode, "performance", "the mode clicked is chosen");
            verify(field.activeFocus, "the search field keeps the keys");
        }
        function test_a_tap_on_a_slider_mutes_or_moves_it_only() {
            mouseClick(vol, 9, vol.height / 2);
            verify(root.mutedNow, "the speaker mutes");
            mouseClick(vol, vol.width - 30, vol.height / 2);
            verify(root.moves > 0, "the groove moves the level");
            compare(root.entered, 0, "the row's entry is never run");
            verify(field.activeFocus, "the search field keeps the keys");
        }
        function test_a_click_beside_the_control_runs_the_entry() {
            mouseClick(row, 40, row.height / 2);
            compare(root.entered, 1, "the row's entry runs");
            compare(root.flipped, 0, "the switch is left alone");
        }
        function test_everywhere_else_a_click_takes_focus() {
            mouseClick(plain);
            verify(plain.activeFocus, "a panel's switch takes focus");
            mouseClick(plainModes, plainModes.width - 20, plainModes.height / 2);
            verify(plainModes.activeFocus, "a panel's choice takes focus");
        }
    }
}
QML

out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QML_IMPORT_PATH="$work" \
    "$RUNNER" -import "$work" -input "$work/components/tst_result_control.qml" 2>&1)
rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL|Totals)' || true
if ((rc != 0)) || grep -q '^FAIL' <<<"$out"; then
    printf '%s\n' "$out" | tail -n 30
    echo "shell result control: FAIL"
    exit 1
fi
echo "shell result control: ok"
