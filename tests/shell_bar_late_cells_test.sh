#!/usr/bin/env bash
# simurvan:lane host arch
# The bar's late cells show (ADR 0263). Bluetooth and the system tray are
# loaded a moment after the bar (ADR 0036, 0187), each in a Loader sized by
# what the cell has to show. Sizing it by the cell's own `visible` never
# showed them: `visible` reads false inside a hidden Loader, and the Loader
# stayed hidden because its width was 0 (Saman's Acer Nitro 5, 2026-12-22:
# no Bluetooth on the bar, no tray).
#  1. read from the files: every late cell says `shown`, Bar.qml sizes its
#     Loaders by it and never by an item's `visible`;
#  2. run: Bar.qml's own Loader lines, with a stub cell, under Qt's qml
#     runtime: the cell gets its width (skipped where Qt has no runtime;
#     CI's Quickshell job has one).
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
QML=
for q in ${LATE_CELLS_QML:-} /usr/lib/qt6/bin/qml /usr/bin/qml6; do
    [[ -x $q ]] && { QML=$q; break; }
done
python3 - "$ROOT" "$QML" <<'PY'
import os, re, subprocess, sys, tempfile
root, qml = sys.argv[1], sys.argv[2]
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
def rd(p):
    return open(os.path.join(root, p)).read()

bar = rd("shell/bar/Bar.qml")
loaders = re.findall(r"Loader \{(.*?)\n\s*\}", bar, re.S)
late = [l for l in loaders if 'source: "BluetoothCell.qml"' in l or 'source: "Tray.qml"' in l]
ok("Bluetooth and the tray are loaded late", len(late) == 2)
for l in late:
    name = re.search(r'source: "(\w+)\.qml"', l).group(1)
    ok(name + ": shown by the cell's `shown`", "visible: item !== null && item.shown" in l)
# ADR 0282: every cell sits in a slot that is never hidden itself, so a
# cell's `visible` reads its own wish; the slot takes the cell's size only
# while it shows, and nothing where it is hidden.
slot = bar.split("id: slot")[1].split("DragHandler")[0]
ok("0282: a cell's slot is never hidden itself", "\n                visible:" not in slot)
ok("0282: the slot is sized by whether its cell shows", "readonly property bool shown: item !== null && item.visible" in slot
   and "width: shown ? item.implicitWidth : 0" in slot and "height: shown ? item.implicitHeight : 0" in slot)
for f in ["shell/bar/BluetoothCell.qml", "shell/bar/Tray.qml"]:
    t = rd(f)
    ok(f + " says whether it has anything to show", re.search(r"readonly property bool shown:", t) is not None and "visible: shown" in t)
ok("Bluetooth shows where there is an adapter", "readonly property bool shown: adapter !== null" in rd("shell/bar/BluetoothCell.qml"))
ok("the tray shows when an app is in it", "readonly property bool shown: SystemTray.items.values.length > 0" in rd("shell/bar/Tray.qml"))
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0263-the-bars-late-cells-show.md"))
   and "0263-the-bars-late-cells-show.md" in rd("docs/adr/README.md"))

if not qml:
    print("skip: no Qt qml runtime for the run")
elif late:
    v = re.search(r"\n(\s*visible: .*)", late[0]).group(1).strip()
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, "Cell.qml"), "w").write(
            "import QtQuick\nItem { readonly property bool shown: true; visible: shown; implicitWidth: 40; implicitHeight: 20 }\n")
        open(os.path.join(d, "Late.qml"), "w").write(
            "import QtQuick\nLoader { %s; source: \"Cell.qml\" }\n" % v)
        open(os.path.join(d, "run.qml"), "w").write(
            "import QtQuick\nItem {\n Loader { id: l; readonly property bool shown: item !== null && item.visible;"
            " width: shown ? item.implicitWidth : 0; height: shown ? item.implicitHeight : 0; source: \"Late.qml\" }\n"
            " Timer { interval: 50; running: true; onTriggered: { console.log(\"late-cell \" + l.width + \" \" + l.shown); Qt.quit(); } }\n}\n")
        env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_FORCE_STDERR_LOGGING="1")
        try:
            out = subprocess.run([qml, os.path.join(d, "run.qml")], capture_output=True, text=True, timeout=30, env=env)
            text = out.stdout + out.stderr
        except Exception as e:
            text = str(e)
        m = re.search(r"late-cell (\S+) (\S+)", text)
        ok("run: a loaded cell with something to show gets its width (" + (m.group(1) if m else text.strip()[-200:]) + ")",
           m is not None and m.group(1) == "40" and m.group(2) == "true")

print("bar late cells: %d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
