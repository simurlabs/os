#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the QML below is written with literal $
# The About room (ADR 0257), in two parts.
#
#  1. The code (always, python3): the logo is Simurvan's own vector,
#     a byte-for-byte copy of docs/assets/simurgh/simurgh.svg under its
#     licence, never a raster; SimurghLogo gives Qt the size in logical
#     pixels (Qt draws a vector at the window's pixels itself), never
#     multiplied again by the ratio; the room reads `simurvan system
#     about` once when it opens and never on a timer; no monospace, no
#     capitals, no per-frame animation.
#  2. The room itself (needs Qt 6's qmltestrunner with QtTest and Qt SVG;
#     offscreen, software renderer), with stand-ins for the shell's
#     services and for Quickshell:
#     - the logo at 100%, 150% and 200% is drawn at the screen's own
#       pixels (as sharp as the same vector drawn far larger and shrunk,
#       measured on Qt's own picture of it), on whole screen pixels;
#     - every row is a value the stand-in machine gave, and a value it
#       did not give has no row (no "unknown");
#     - C, and Enter on "Copy system info", put AboutText.text on the
#       clipboard through wl-copy; Tab walks Copy, Health check, Source
#       code; D runs the health check;
#     - right to left, the logo sits on the right;
#     - the layout settles in one pass (no recursive rearrange);
#     - the card is a square that its content fills evenly (the foot on
#       its bottom edge, no empty band), each group's names only as wide
#       as the longest; a machine with everything scrolls inside it.
#
#   tests/shell_about_test.sh
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
ok() { # ok NAME STATUS
    if [[ $2 == 0 ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi
}

# ---- 1. The code
python3 - "$ROOT" <<'PY'
import hashlib, os, re, sys
root = sys.argv[1]
fails = []
passed = [0]
def ok(name, cond):
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
        print("FAIL " + name)
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
def sha(p):
    try:
        return hashlib.sha256(open(os.path.join(root, p), "rb").read()).hexdigest()
    except OSError:
        return "missing:" + p

logo = rd("shell/components/art/simurgh.svg")
ok("the logo is the official artwork, byte for byte", sha("shell/components/art/simurgh.svg") == sha("docs/assets/simurgh/simurgh.svg"))
ok("the logo is a vector: an SVG with a viewBox and paths, no picture inside",
   logo.startswith("<svg") and "viewBox=" in logo and "<path" in logo and "<image" not in logo and "base64" not in logo)
ok("its licence covers the copy in the shell", "shell/components/art/simurgh.svg" in rd("docs/assets/simurgh/LICENSE"))

mark = rd("shell/components/SimurghLogo.qml")
ok("SimurghLogo draws art/simurgh.svg", 'source: "art/simurgh.svg"' in mark)
ok("its sourceSize is the size in logical pixels, which Qt multiplies by the window's ratio",
   "sourceSize: Qt.size(root.size, root.size)" in mark)
ok("never multiplied by the ratio a second time", not re.search(r"sourceSize[^\n]*ratio", mark))
ok("the ratio is the window's own (fractional), not the screen's whole number",
   "root.QsWindow.window.devicePixelRatio" in mark and "Screen.devicePixelRatio >" not in mark)
ok("its arrival runs on the render thread", "OpacityAnimator" in mark and "ScaleAnimator" in mark)

page = rd("shell/panels/about/AboutPage.qml")
sysq = rd("shell/services/System.qml")
ok("the room shows the logo", "SimurghLogo {" in page)
ok("it reads the machine once when it opens", "Component.onCompleted: System.loadAbout()" in page and '["simurvan", "system", "about"]' in sysq)
ok("never on a timer", not re.search(r"Timer\s*\{[^}]*loadAbout", sysq + page, re.S) and "aboutProc.running = true" not in re.sub(r"function loadAbout\(\)[^}]*\}", "", sysq))
ok("it copies AboutText.text with wl-copy", '"wl-copy", "--", AboutText.text(root.a)' in page)
ok("C copies, D runs the health check", "Qt.Key_C" in page and "Qt.Key_D" in page)
ok("it lays itself out right to left when the shell does", "LayoutMirroring.enabled: Ui.rightToLeft" in page)
both = page + mark
ok("no monospace and no capitals", "fontMono" not in both and "Font.AllUppercase" not in both and "capitalization" not in both)
ok("no animation that runs script per frame", not re.search(r"\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation)\b", both))
ok("numbers in tabular figures", '"tnum": 1' in page)

print(f"shell about (code): {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
ok "the code" $?

# ---- 2. The room itself
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "shell_about_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/shell-about.XXXXXX")
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/imports/Quickshell"
cp -r "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
singleton Layers 1.0 Layers.qml
singleton System 1.0 System.qml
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
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property color warning: "#e0b050"
    property color success: "#7fbf7a"
    property color shadow: "#000000"
    property int borderWidth: 1
    property int radiusSmall: 8
    property bool rounded: false
    property int radiusPill: 0
    property int radiusInner: 12
    property int radiusWindow: 0
    property int windowBorder: 2
    property int motion: 0
    property int motionFast: 0
    property int motionSlow: 0
    property int curve: Easing.OutQuint
    property bool dark: true
    property bool reducedMotion: true
    property string font: "Inter"
}
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; function glassy(c) { return c } }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: false
    function key(event, letters) { const k = event.key; if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown].indexOf(k) >= 0 || letters === true && [Qt.Key_H, Qt.Key_J, Qt.Key_K, Qt.Key_L].indexOf(k) >= 0) keysShown = true; }
    function pointerMoved(p) {}
    property bool rightToLeft: false
    property string parentPage: ""
    property int closed: 0
    function back() {}
    function close() { closed++; }
}
EOF
cat >"$work/imports/qs/services/Layers.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property var bar: ({ height: 34 }) }
EOF
# The machine as `simurvan system about` would give it; the test swaps it.
cat >"$work/imports/qs/services/System.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var about: ({})
    property int loads: 0
    property var ran: []
    function loadAbout() { loads++; }
    function run(name) { ran = ran.concat([name]); }
}
EOF
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
singleton Quickshell 1.0 Quickshell.qml
singleton QsWindow 1.0 QsWindow.qml
EOF
cat >"$work/imports/Quickshell/Quickshell.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var detached: []
    function execDetached(cmd) { detached = detached.concat([cmd]); }
    function env(k) { return ""; }
}
EOF
# The window's ratio, as Quickshell's QsWindow gives it.
cat >"$work/imports/Quickshell/QsWindow.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property var window: QtObject { property real devicePixelRatio: 1 } }
EOF

# The logo, at the ratio this run's screen has (QT_SCALE_FACTOR): drawn
# beside the same vector drawn four times larger and shrunk (the sharpest
# it can be) and beside it drawn at half the pixels (soft), each grabbed
# at the screen's pixels and written as a PPM for part 3 to measure.
cat >"$work/tst_about_logo.qml" <<EOF
import QtQuick
import QtTest
import Quickshell
import qs.components

Item {
    id: host
    width: 520
    height: 200
    readonly property real ratio: Number("\${SCALE}")
    Component.onCompleted: QsWindow.window.devicePixelRatio = host.ratio

    Item {
        x: 11
        y: 13.5
        SimurghLogo { id: logo; size: 104 }
    }
    Image { id: sharpest; x: 140; y: 13; width: 104; height: 104; source: "file://$ROOT/shell/components/art/simurgh.svg"; sourceSize: Qt.size(416, 416); smooth: true }
    Image { id: soft; x: 260; y: 13; width: 104; height: 104; source: "file://$ROOT/shell/components/art/simurgh.svg"; sourceSize: Qt.size(52, 52); smooth: true }

    TestCase {
        name: "AboutLogo"
        when: windowShown

        function grab(item, file) {
            let done = false;
            item.grabToImage(r => { r.saveToFile(file); done = true; }, Qt.size(104, 104));
            tryVerify(() => done, 5000, "grabbed " + file);
        }

        function test_logo() {
            tryVerify(() => logo.children[0].status === Image.Ready && sharpest.status === Image.Ready && soft.status === Image.Ready, 5000, "the pictures load");
            compare(logo.ratio, host.ratio, "the window's ratio");
            compare(logo.pixels, Math.round(104 * host.ratio), "drawn at the screen's pixels");
            const img = logo.children[0];
            compare(img.sourceSize.width, 104, "sourceSize in logical pixels: Qt multiplies it by the ratio");
            compare(img.status, Image.Ready, "the SVG loads");
            // On whole screen pixels: 11 and 13.5 logical are 16.5 and
            // 20.25 screen pixels at 150%.
            const at = img.mapToItem(null, 0, 0);
            const px = at.x * host.ratio, py = at.y * host.ratio;
            verify(Math.abs(px - Math.round(px)) < 0.001 && Math.abs(py - Math.round(py)) < 0.001, "on the pixel grid: " + px + "," + py);
            grab(img, "$work/logo-\${SCALE}.ppm");
            grab(sharpest, "$work/sharpest-\${SCALE}.ppm");
            grab(soft, "$work/soft-\${SCALE}.ppm");
        }
    }
}
EOF

# The room, with a machine that says everything and one that says little.
cat >"$work/tst_about_room.qml" <<EOF
import QtQuick
import QtTest
import Quickshell
import qs.services
import "file://$ROOT/shell/panels/about"
import "file://$ROOT/shell/services/About.js" as AboutText

Item {
    id: host
    width: 700
    height: 1000

    readonly property var full: ({
        system: "Simurvan", version: "0.1.0-alpha.2", build: "rolling", kernel: "6.12.4-arch1-1", hostname: "simurgh",
        model: "Dell Latitude 5420", cpu: "Intel Core i5-1145G7", cores: 8, memory_bytes: 17179869184, memory_available_bytes: 8589934592,
        gpus: ["Intel Iris Xe Graphics"], disk_bytes: 512110190592, disk_free_bytes: 300000000000, uptime_seconds: 3700,
        boot: "UEFI", firmware_version: "1.23.0", architecture: "x86_64", channel: "testing", revision: "r1500.g0123abcd",
        built_at: 1797800000, quickshell_version: "0.3.2", hyprland_version: "0.52.1", packages: 1043,
        installed_at: 1796700000, updated_at: 1797830000, home_url: "https://github.com/simurlabs/os",
        displays: [{ name: "eDP-1", title: "BOE NE135", width: 2880, height: 1920, refresh: 120, scale: 2, builtin: true, inches: 13.5 }],
        graphics: [{ name: "Intel Iris Xe Graphics", driver: "i915", vram_bytes: 0, boot: true, screens: ["eDP-1"], software: false }],
        cpu_sockets: 1, cpu_cores: 4, chassis: "laptop", virtualization: "",
        batteries: [{ name: "BAT0", maker: "SMP", model: "5B10W13975", technology: "Li-poly", health_percent: 86, charge_percent: 76, cycles: 212, status: "Discharging" }],
        drives: []
    })
    // Everything a big machine can have at once: three screens, three
    // graphics cards, two batteries, two more drives, two sockets.
    readonly property var many: Object.assign({}, host.full, {
        model: "Lenovo ThinkPad X1 Carbon Gen 10", cpu: "12th Gen Intel Core i7-1260P", cores: 32, cpu_cores: 16, cpu_sockets: 2,
        displays: [
            { name: "eDP-1", title: "BOE NE135", width: 2880, height: 1920, refresh: 120, scale: 2, builtin: true, inches: 13.5 },
            { name: "DP-1", title: "Dell U2723QE", width: 3840, height: 2160, refresh: 60, scale: 1.5, builtin: false, inches: 27 },
            { name: "HDMI-A-1", title: "", width: 1920, height: 1080, refresh: 60, scale: 1, builtin: false, inches: 0 }
        ],
        graphics: [
            { name: "Intel Iris Xe Graphics", driver: "i915", vram_bytes: 0, boot: true, screens: ["eDP-1"], software: false },
            { name: "NVIDIA GeForce RTX 3050 Mobile", driver: "nvidia", vram_bytes: 0, boot: false, screens: ["DP-1", "HDMI-A-1"], software: false },
            { name: "AMD Radeon RX 6800", driver: "amdgpu", vram_bytes: 17163091968, boot: false, screens: [], software: false }
        ],
        batteries: [
            { name: "BAT0", maker: "SMP", model: "5B10W13975", technology: "Li-poly", health_percent: 86, charge_percent: 76, cycles: 212, status: "Discharging" },
            { name: "BAT1", maker: "", model: "", technology: "", health_percent: 75, charge_percent: null, cycles: null, status: "" }
        ],
        drives: [{ mount: "/mnt/Big Data", total_bytes: 1000204886016, free_bytes: 225485783040 }, { mount: "/srv", total_bytes: 500107862016, free_bytes: 400000000000 }]
    })
    readonly property var little: ({ system: "Simurvan", kernel: "6.12.4-arch1-1", architecture: "x86_64", boot: "BIOS", memory_bytes: 4294967296 })

    Component { id: room; AboutPage { width: 564 } }
    // As the panel holds it: the page fills the card less its 18 px padding.
    Component { id: sized; AboutPage { width: preferredWidth - 36 } }

    function texts(item, out) {
        if (!item || !item.visible)
            return out;
        if (item.text !== undefined && typeof item.text === "string" && item.text !== "")
            out.push(item.text);
        for (let i = 0; i < item.children.length; i++)
            texts(item.children[i], out);
        if (item.contentItem && item.contentItem !== item)
            texts(item.contentItem, out);
        return out;
    }
    function find(item, test) {
        if (!item)
            return null;
        if (test(item))
            return item;
        const kids = item.contentItem && item.contentItem !== item ? Array.from(item.children).concat([item.contentItem]) : item.children;
        for (let i = 0; i < kids.length; i++) {
            const f = find(kids[i], test);
            if (f)
                return f;
        }
        return null;
    }

    TestCase {
        name: "AboutRoom"
        when: windowShown

        function open(a, rtl) {
            System.about = a;
            Ui.rightToLeft = !!rtl;
            Quickshell.detached = [];
            const p = createTemporaryObject(room, host);
            verify(p, "the room is made");
            p.first.forceActiveFocus();
            waitForRendering(host);
            return p;
        }

        function test_every_row_is_what_the_machine_said() {
            const p = open(host.full);
            verify(System.loads > 0, "it asks the machine when it opens");
            const shown = texts(p, []);
            for (const g of AboutText.groups(host.full)) {
                verify(shown.indexOf(g.title) >= 0, "group " + g.title);
                for (const r of g.rows) {
                    verify(r[0] === "" || shown.indexOf(r[0]) >= 0, "row name " + r[0]);
                    verify(shown.indexOf(AboutText.keep(r[1])) >= 0, "row value " + r[1]);
                    verify(r[2] === "" || shown.indexOf(AboutText.keep(r[2])) >= 0, "row detail " + r[2]);
                }
            }
            verify(shown.indexOf("Simurvan") >= 0 && shown.indexOf("0.1.0-alpha.2") >= 0 && shown.indexOf("Testing") >= 0, "the headline");
            verify(shown.indexOf(AboutText.keep("2880 × 1920 · 120 Hz · 2×")) >= 0 && shown.indexOf(AboutText.keep("BOE NE135 · built-in · 13.5″")) >= 0, "the screen");
            verify(shown.indexOf("Health 86% · 212 cycles") >= 0 && shown.indexOf("Laptop") >= 0 && shown.indexOf("4 cores · 8 threads") >= 0, "battery, kind, cores");
            verify(shown.indexOf("Hyprland 0.52.1") >= 0 && shown.indexOf("1043") >= 0, "compositor and packages");
            verify(shown.filter(t => /unknown/i.test(t)).length === 0, "never unknown");
        }

        function test_what_the_machine_did_not_say_has_no_row() {
            const p = open(host.little);
            const shown = texts(p, []);
            for (const gone of ["Computer", "Processor", "Graphics", "Display", "Displays", "Battery", "Batteries", "Drive", "Drives", "Compositor", "Packages", "Installed", "Last update", "Desktop shell", "Disk", "Source code"])
                verify(shown.indexOf(gone) < 0, "no " + gone + " row");
            verify(shown.indexOf("Kernel") >= 0 && shown.indexOf("6.12.4-arch1-1") >= 0, "what it said is there");
            verify(shown.indexOf("Testing") < 0 && shown.filter(t => /unknown/i.test(t)).length === 0, "no channel, no unknown");
        }

        function test_copy_and_keys() {
            const p = open(host.full);
            keyClick(Qt.Key_C);
            compare(Quickshell.detached.length, 1, "C copies");
            compare(JSON.stringify(Quickshell.detached[0]), JSON.stringify(["wl-copy", "--", AboutText.text(host.full)]));
            verify(p.first.activeFocus, "Copy system info holds the keys first");
            keyClick(Qt.Key_Return);
            compare(Quickshell.detached.length, 2, "Enter on Copy system info copies");
            keyClick(Qt.Key_Tab);
            verify(find(p, i => i.text === "Health check" && i.activeFocusOnTab).activeFocus, "Tab: Health check");
            keyClick(Qt.Key_Tab);
            verify(find(p, i => i.text === "Source code" && i.activeFocusOnTab).activeFocus, "Tab: Source code");
            keyClick(Qt.Key_Tab);
            verify(p.first.activeFocus, "Tab: back to Copy system info");
            const before = System.ran.length;
            keyClick(Qt.Key_D);
            compare(System.ran[before], "doctor", "D runs the health check");
        }

        // Saman (2026-12-21): the card is a square, not a tall or a wide
        // card. Its width over its height (the panel caps the height at
        // the screen less the bar and 48 px) is within 0.9 and 1.1 on
        // common screens, and from 1366x768 up everything fits in it with
        // no scrolling, two screens included.
        function test_the_card_is_a_square() {
            System.about = Object.assign({}, host.full, { displays: host.full.displays.concat([{ name: "DP-1", title: "Dell U2723QE", width: 3840, height: 2160, refresh: 60, scale: 1.5 }]) });
            Ui.rightToLeft = false;
            for (const h of [768, 800, 900, 1080, 1200, 1440, 1600, 2160]) {
                const p = createTemporaryObject(sized, host, { screenHeight: h });
                verify(p, "the room is made at " + h);
                waitForRendering(host);
                const w = p.preferredWidth;
                const ch = Math.min(p.implicitHeight + 36, h - 34 - 48);
                const ratio = w / ch;
                verify(ratio >= 0.9 && ratio <= 1.1, "square at a screen " + h + " tall: " + w + "x" + ch + " (" + ratio.toFixed(3) + ")");
                const flick = find(p, i => i.objectName === "aboutScroll");
                verify(flick, "the scrolling part");
                verify(flick.contentHeight <= flick.height + 0.5, "everything fits at " + h + ": " + flick.contentHeight + " in " + flick.height);
            }
        }

        // On a screen too short for the square the card is held to what
        // the screen leaves (the panel caps it there), and the page with
        // it: the scrolling part ends inside the card, so its foot can be
        // scrolled into view whole.
        function test_a_short_screen_scrolls_inside_the_card() {
            System.about = host.full;
            Ui.rightToLeft = false;
            for (const h of [480, 600, 700]) {
                const p = createTemporaryObject(sized, host, { screenHeight: h });
                waitForRendering(host);
                const room = h - 34 - 48;
                verify(p.implicitHeight + 36 <= room, "the page fits the card at " + h + ": " + (p.implicitHeight + 36) + " in " + room);
                const flick = find(p, i => i.objectName === "aboutScroll");
                verify(flick.y + flick.height <= p.implicitHeight + 0.5, "the scrolling part ends inside the page at " + h);
            }
        }


        function rowsOf(p) {
            const out = [];
            const walk = i => {
                if (!i)
                    return;
                if (i.objectName === "aboutRow" && i.visible)
                    out.push(i);
                for (let k = 0; k < i.children.length; k++)
                    walk(i.children[k]);
                if (i.contentItem && i.contentItem !== i)
                    walk(i.contentItem);
            };
            walk(p);
            return out;
        }

        // Saman (2026-12-21 20:28): the square is filled evenly. Where it
        // all fits, the foot sits on the card's bottom edge and the room
        // left over goes to the rows and the gaps between the parts, none
        // of them an empty band; each group's names take only the width
        // of its longest name.
        function test_the_square_is_filled_evenly() {
            System.about = host.full;
            Ui.rightToLeft = false;
            for (const h of [768, 1000, 1080, 1440, 2160]) {
                const p = createTemporaryObject(sized, host, { screenHeight: h });
                waitForRendering(host);
                const flick = find(p, i => i.objectName === "aboutScroll");
                const foot = find(p, i => i.objectName === "aboutFoot");
                const groups = find(p, i => i.objectName === "aboutGroups");
                verify(flick.contentHeight <= flick.height + 0.5, "it fits at " + h);
                const footEnd = foot.mapToItem(flick, 0, foot.height).y;
                verify(Math.abs(flick.height - footEnd) <= 2, "the foot on the card's bottom edge at " + h + ": " + footEnd + " of " + flick.height);
                const rows = rowsOf(p);
                verify(rows.length > 8, "rows found");
                let last = 0;
                for (const r of rows)
                    last = Math.max(last, r.mapToItem(flick, 0, r.height).y);
                const gap = foot.mapToItem(flick, 0, 0).y - last;
                verify(gap >= 12 && gap <= 40, "no empty band above the foot at " + h + ": " + gap);
                const gTop = groups.mapToItem(flick, 0, 0).y;
                const tilesEnd = 8 + 94;
                verify(gTop - tilesEnd >= 12 && gTop - tilesEnd <= 32, "the gap under the tiles at " + h + ": " + (gTop - tilesEnd));
            }
        }

        function test_the_names_take_only_the_width_they_need() {
            System.about = host.full;
            const p = createTemporaryObject(sized, host, { screenHeight: 1000 });
            waitForRendering(host);
            const byGroup = {};
            for (const r of rowsOf(p)) {
                const key = find(r, i => i.objectName === "aboutKey");
                const value = find(r, i => i.objectName === "aboutValue");
                const gx = r.parent;
                byGroup[gx] = byGroup[gx] || { w: [], need: 0 };
                byGroup[gx].w.push(key.width);
                byGroup[gx].need = Math.max(byGroup[gx].need, key.implicitWidth);
                const vx = value.mapToItem(r, 0, 0).x;
                verify(Math.abs(vx - (2 + key.width + 16)) <= 1, "the value starts 16 px after the names: " + vx);
            }
            const gs = Object.keys(byGroup);
            compare(gs.length, 2, "two groups");
            for (const g of gs) {
                const b = byGroup[g];
                verify(b.w.every(w => w === b.w[0]), "one name column per group: " + b.w);
                verify(b.w[0] >= Math.floor(b.need) && b.w[0] <= Math.ceil(b.need) + 1, "as wide as its longest name: " + b.w[0] + " for " + b.need);
                verify(b.w[0] < 100, "narrower than the old fixed 100 px: " + b.w[0]);
            }
            // The computer's name no longer leaves "10" alone on a line.
            const v = find(p, i => i.objectName === "aboutValue" && i.text.indexOf("Dell") === 0);
            verify(v && v.lineCount === 1, "a short model stays on one line");
        }

        // Every item a big machine has is listed; the card stays the
        // square it is, never stretched: the groups scroll under the
        // headline, and the foot can be scrolled to.
        function test_a_machine_with_everything_scrolls_inside_the_square() {
            System.about = host.many;
            Ui.rightToLeft = false;
            const shown = texts(createTemporaryObject(room, host), []);
            for (const want of ["Displays", "Batteries", "Drives", "NVIDIA GeForce RTX 3050 Mobile", "AMD Radeon RX 6800", "/mnt/Big Data", "/srv", "2 sockets · 16 cores · 32 threads", "shows DP-1, HDMI-A-1", "16 GB own memory", "Health 75%"])
                verify(shown.indexOf(AboutText.keep(want)) >= 0 || shown.indexOf(want) >= 0, "listed: " + want);
            for (const h of [768, 1000, 2160]) {
                const p = createTemporaryObject(sized, host, { screenHeight: h });
                waitForRendering(host);
                const ch = Math.min(p.implicitHeight + 36, h - 34 - 48);
                const ratio = p.preferredWidth / ch;
                verify(ratio >= 0.9 && ratio <= 1.1, "still square at " + h + ": " + ratio.toFixed(3));
                const flick = find(p, i => i.objectName === "aboutScroll");
                verify(flick.interactive && flick.contentHeight > flick.height, "the groups scroll at " + h);
                flick.contentY = flick.contentHeight - flick.height;
                const foot = find(p, i => i.objectName === "aboutFoot");
                const end = foot.mapToItem(flick, 0, foot.height).y;
                verify(end <= flick.height + 0.5 && end > 0, "the foot scrolled into view at " + h);
                verify(flick.y > 100, "the headline stays above");
            }
        }

        function test_right_to_left() {
            const ltr = open(host.full, false);
            const l1 = find(ltr, i => i.pixels !== undefined && i.offset !== undefined);
            verify(l1.mapToItem(ltr, 0, 0).x < ltr.width / 2, "left to right: the logo on the left");
            const rtl = open(host.full, true);
            const l2 = find(rtl, i => i.pixels !== undefined && i.offset !== undefined);
            verify(l2.mapToItem(rtl, 0, 0).x > rtl.width / 2, "right to left: the logo on the right");
            Ui.rightToLeft = false;
        }
    }
}
EOF

run() { # run SCALE FILE
    SCALE=$1 envsubst '${SCALE}' <"$work/$2" >"$work/run-$2"
    QT_SCALE_FACTOR=$1 QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software \
        "$RUNNER" -import "$work/imports" -input "$work/run-$2" >"$work/out-$1-$2.log" 2>&1
    local rc=$?
    ((rc == 0)) || tail -n 25 "$work/out-$1-$2.log"
    return $rc
}
command -v envsubst >/dev/null 2>&1 || envsubst() { python3 -c 'import os,sys; sys.stdout.write(sys.stdin.read().replace("${SCALE}", os.environ["SCALE"]))'; }

for s in 1 1.5 2; do
    run "$s" tst_about_logo.qml
    ok "the logo at ${s}x: the window's pixels, on the grid" $?
done
run 1 tst_about_room.qml
ok "the room: rows, missing rows, copy, keys, right to left" $?
# A value that wraps must not change the width it wrapped in: the layout
# settles in one pass, never Qt's "recursive rearrange" (it gives up after
# two passes and leaves the rows where they fell).
! grep -q "recursive rearrange" "$work/out-1-tst_about_room.qml.log"
ok "the room's layout settles in one pass (no recursive rearrange)" $?

# ---- 3. The logo's sharpness, measured on Qt's own pictures: the sum of
# the steps between neighbouring pixels, against the same vector drawn
# far larger and shrunk. Drawn at the screen's pixels it is as sharp; at
# half of them (the control) it is clearly not.
python3 - "$work" <<'PY'
import os, sys
work = sys.argv[1]
def energy(p):
    d = open(p, "rb").read()
    parts = d.split(maxsplit=4)
    w, h, px = int(parts[1]), int(parts[2]), parts[4]
    e = 0
    for y in range(h):
        row = px[y * w * 3:(y + 1) * w * 3]
        e += sum(abs(row[i] - row[i - 3]) for i in range(3, w * 3))
    return w, h, e
bad = 0
for s in ("1", "1.5", "2"):
    try:
        lw, lh, le = energy(f"{work}/logo-{s}.ppm")
        _, _, se = energy(f"{work}/sharpest-{s}.ppm")
        _, _, xe = energy(f"{work}/soft-{s}.ppm")
    except (OSError, ValueError, IndexError) as e:
        print(f"FAIL the logo at {s}x was not grabbed: {e}")
        bad += 1
        continue
    want = round(104 * float(s))
    print(f"the logo at {s}x: {lw}x{lh} screen pixels, {le / se:.3f} as sharp as the sharpest; drawn at half the pixels {xe / se:.3f}")
    if (lw, lh) != (want, want):
        print(f"FAIL the logo at {s}x is {lw}x{lh} screen pixels, not {want}")
        bad += 1
    if le < 0.95 * se:
        print(f"FAIL the logo at {s}x is soft: {le / se:.3f} of the sharpest")
        bad += 1
    if xe > 0.9 * se:
        print(f"FAIL the measure cannot tell a soft logo at {s}x: {xe / se:.3f}")
        bad += 1
sys.exit(1 if bad else 0)
PY
ok "the logo is as sharp as the vector allows at 1x, 1.5x and 2x" $?

echo "shell about: $PASS passed, $FAIL failed"
((FAIL == 0))
