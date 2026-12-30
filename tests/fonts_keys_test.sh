#!/usr/bin/env bash
# simurvan:lane arch
# The Fonts room by the keys (ADR 0339), real key presses in the real
# FontsView with a stub Fonts service:
#  - Up and Down choose, round at the ends; the font in use is chosen first;
#  - Enter, and Space with no words, set the system font;
#  - a letter searches; Backspace erases, then with no words goes back;
#  - Esc closes the menu (ADR 0342).
#
#   tests/fonts_keys_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "fonts_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/fonts-keys.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/imports/Quickshell"
cp -r "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

cp "$ROOT/shell/services/KeysLogic.js" "$work/imports/qs/services/"
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
singleton Status 1.0 Status.qml
singleton Keyboard 1.0 Keyboard.qml
singleton Menu 1.0 Menu.qml
singleton Fonts 1.0 Fonts.qml

EOF
cat >"$work/imports/qs/services/Theme.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#e8794a"
    property color accentInk: "#1b1410"
    property color accentSoft: "#4a2e22"
    property color base: "#141110"
    property color surface: "#1f1a18"
    property color raised: "#2a2421"
    property color border: "#3a322e"
    property color text: "#f2e8e2"
    property color subtext: "#cbbcb3"
    property color muted: "#8f817a"
    property color warning: "#e0b04a"
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property color success: "#7fbf7a"
    property color glassHover: Qt.alpha(text, 0.07)
    property color glassPressed: Qt.alpha(text, 0.13)
    property color glassEdge: Qt.alpha(text, 0.12)
    property color cursorFill: Qt.alpha(accent, 0.14)
    property color cursorEdge: Qt.alpha(accent, 0.6)
    property int borderWidth: 1
    property int radiusSmall: 8
    property bool rounded: false
    property int radiusPill: 0
    property int radiusInner: 12
    property int motion: 0
    property int motionFast: 0
    property bool dark: true
    property bool reducedMotion: true
    property string font: "Inter"
}
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; property var choice: ({ theme: "night", by_hour: false }); property string showing: "night"; function glassy(c) { return c } }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: false
    function key(event, letters) { const k = event.key; if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown].indexOf(k) >= 0 || letters === true && [Qt.Key_H, Qt.Key_J, Qt.Key_K, Qt.Key_L].indexOf(k) >= 0) keysShown = true; }
    function pointerMoved(p) {}
    property bool rightToLeft: false
    property bool launcherOpen: true
    property string menuPage: "settings"
    property string menuFrom: ""
    property string barEdge: "bottom"
    property int resets: 0
    function setBarEdge(e) { barEdge = e; }
    function resetBarOrder() { resets++; }
}
EOF
cat >"$work/imports/qs/services/Status.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property string wifiSsid: "Home"; property var powerProfile: "balanced"; property var dnd: false }
EOF
cat >"$work/imports/qs/services/Keyboard.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property var layouts: ["us", "ir"]; function titleOf(l) { return l === "us" ? "English" : "Persian"; } }
EOF
cat >"$work/imports/qs/services/Menu.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var opened: []
    property var items: [
        { id: "panel:wifi", title: "Wi-Fi", icon: "wifi", words: "wifi wireless network internet" },
        { id: "panel:sound", title: "Sound", icon: "volume", words: "sound audio volume speaker microphone" },
        { id: "sys:wifi-restart", title: "Restart Wi-Fi", icon: "wifi" },
        { id: "sys:bluetooth-restart", title: "Restart Bluetooth", icon: "bluetooth" },
        { id: "sys:sound-restart", title: "Restart sound", icon: "volume" },
        { id: "sys:shell-restart", title: "Restart desktop shell", icon: "refresh" },
        { id: "sys:doctor", title: "Health check", icon: "heart" }
    ]
    function openId(id) { opened = opened.concat([id]); }
    function open(it) { opened = opened.concat([it.id]); }
}
EOF
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
singleton Quickshell 1.0 Quickshell.qml
EOF
cat >"$work/imports/Quickshell/Quickshell.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function env(n) { return ""; } }
EOF

cat >"$work/imports/qs/services/Fonts.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var fonts: [
        { family: "DejaVu Sans", fresh: false, fits: true },
        { family: "Inter", fresh: false, fits: true },
        { family: "Nimbus Sans", fresh: true, fits: true },
        { family: "Utopia", fresh: false, fits: true }
    ]
    property string sans: "Inter"
    property string error: ""
    property int loads: 0
    property var sets: []
    function load() { loads++; }
    function set(f) { sets = sets.concat([f]); sans = f; }
}
EOF

cat >"$work/tst_fonts_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"
import "file://$ROOT/shell/launcher/fonts"

Item {
    id: host
    width: 900
    height: 640
    property int backs: 0
    Flickable {
        id: scroller
        width: 800
        height: host.height
        contentHeight: fontsLoader.height
        clip: true
        Loader {
            id: fontsLoader
            width: 800
            active: Ui.menuPage === "fonts"
            sourceComponent: FontsView {
                focus: true
                onBack: host.backs++
                Component.onCompleted: forceActiveFocus()
            }
        }
    }

    TestCase {
        name: "FontsKeys"
        when: windowShown
        function openFonts() {
            Ui.launcherOpen = true;
            Ui.menuPage = "";
            Ui.menuPage = "fonts";
            tryVerify(() => fontsLoader.item !== null && fontsLoader.item.activeFocus, 2000);
            const v = fontsLoader.item;
            v.forceActiveFocus();
            return v;
        }

        function test_1_up_down_choose_round_and_enter_sets() {
            Fonts.sans = "Inter";
            Fonts.sets = [];
            const v = openFonts();
            verify(Fonts.loads > 0, "opening reads the fonts");
            compare(v.cur.family, "Inter", "the font in use is chosen first");
            keyClick(Qt.Key_Down);
            compare(v.cur.family, "Nimbus Sans");
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            compare(v.cur.family, "DejaVu Sans", "Down from the last: round to the first");
            keyClick(Qt.Key_Up);
            compare(v.cur.family, "Utopia", "Up from the first: round to the last");
            keyClick(Qt.Key_Return);
            compare(Fonts.sets, ["Utopia"], "Enter sets the system font");
            keyClick(Qt.Key_Up);
            keyClick(Qt.Key_Space);
            compare(Fonts.sets, ["Utopia", "Nimbus Sans"], "Space with no words sets it too");
        }

        function test_2_letters_search_backspace_backs() {
            Fonts.sans = "Inter";
            const v = openFonts();
            keyClick(Qt.Key_N);
            keyClick(Qt.Key_I);
            keyClick(Qt.Key_M);
            compare(v.words, "nim", "a letter goes to the search");
            compare(v.shown.map(f => f.family), ["Nimbus Sans"]);
            Fonts.sets = [];
            keyClick(Qt.Key_Return);
            compare(Fonts.sets, ["Nimbus Sans"], "Enter sets the one found");
            const was = host.backs;
            for (let i = 0; i < 3; i++)
                keyClick(Qt.Key_Backspace);
            compare(v.words, "", "Backspace erases the words");
            compare(host.backs, was, "and stays while there were words");
            keyClick(Qt.Key_Backspace);
            compare(host.backs, was + 1, "Backspace with no words: back to System");
        }

        function test_3_esc_closes_the_menu() {
            openFonts();
            keyClick(Qt.Key_Escape);
            verify(!Ui.launcherOpen, "Esc closes the menu");
        }

        function test_4_the_tick_and_the_new_mark() {
            Fonts.sans = "Inter";
            const v = openFonts();
            function find(item, out) {
                if (item.objectName === "fontRow")
                    out.push(item);
                for (let i = 0; i < item.children.length; i++)
                    find(item.children[i], out);
                return out;
            }
            const rows = find(v, []);
            compare(rows.length, 4, "one row a font");
            compare(rows.filter(r => r.used).map(r => r.modelData.family), ["Inter"], "one tick, on the system font");
            // The New mark shows on a font not seen before, and only there.
            function marks(item, out) {
                if (item.text === "New" && item.visible)
                    out.push(item);
                for (let i = 0; i < item.children.length; i++)
                    marks(item.children[i], out);
                return out;
            }
            const fresh = rows.filter(r => marks(r, []).length > 0).map(r => r.modelData.family);
            compare(fresh, ["Nimbus Sans"], "New on the fresh font alone");
        }

        function test_5_the_lit_row_stays_in_sight() {
            const v = openFonts();
            scroller.height = 150;
            scroller.contentY = 0;
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            tryVerify(() => scroller.contentY > 0, 2000, "a short card scrolls to the row chosen");
            scroller.height = host.height;
        }
    }
}
EOF

# Offscreen and in software, as CI has no display (review on #401).
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_fonts_keys.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "fonts_keys_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "fonts keys: passed"
