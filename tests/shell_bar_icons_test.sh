#!/usr/bin/env bash
# simurvan:lane arch
# The bar's end icons are one size (ADR 0284): Saman, 2026-12-23, "all of
# them exactly the same size and in step". The shell's own icons (Wi-Fi,
# sound, Bluetooth, battery) were drawn at 20 and the line icons at 16, the
# battery wider than its cell's square.
#  1. read from the files: every icon at the bar's end takes Theme.barIcon,
#     the shell's own ones with `fit`; no other size is written there;
#  2. drawn: every icon of BarIconsSheet.qml at 32 px under Qt's qml
#     runtime (or a shot given in BAR_ICONS_SHOT), its ink measured: each
#     centred in its cell; Wi-Fi, sound, Bluetooth and battery each fill
#     one box, as wide as the display icon and as tall as the speaker; the
#     tall Bluetooth rune is optically matched instead, 15/16 of the icon
#     box tall (Theme.barGlyphTall, ADR 0347: Saman, 2026-12-28, capped at
#     the row it read smaller than the rest). Skipped where Qt has no
#     runtime and BAR_ICONS_SKIP=1.
#
#   tests/shell_bar_icons_test.sh [SHELL_ROOT]
set -uo pipefail
ROOT=${1:-$(cd "$(dirname "$0")/.." && pwd)}
fail=0
python3 - "$ROOT" <<'PY' || fail=1
import os, re, sys
root = sys.argv[1]
def rd(p):
    return open(os.path.join(root, p)).read()
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)
theme = rd("shell/services/Theme.qml")
ok("Theme says the bar's icon size, in whole pixels at 1.25", re.search(r"readonly property int barIcon: 16\b", theme) is not None)
bar = rd("shell/bar/Bar.qml")
end = bar[bar.index('Media.playing ? "pause"'):]
for m in re.finditer(r"\b(Icon|SoundIcon|WifiIcon|BatteryIcon) \{(.*?)(\}|\n\s*\})", end, re.S):
    body = m.group(2)
    ok(m.group(1) + " at the bar's end takes Theme.barIcon", "size: Theme.barIcon" in body)
    if m.group(1) != "Icon":
        ok(m.group(1) + " at the bar's end is fitted", "fit: true" in body)
ok("no other icon size at the bar's end", re.search(r"\bsize: (1[0-9]|2[0-9])\b", end) is None)
ok("no cell at the bar's end pads itself apart", "horizontalPadding:" not in end)
bt = rd("shell/bar/BluetoothCell.qml")
ok("Bluetooth takes Theme.barIcon, fitted", "size: Theme.barIcon" in bt and "fit: true" in bt)
ok("the tray's icons take Theme.barIcon", "size: Theme.barIcon" in rd("shell/bar/Tray.qml") and "implicitSize: root.size" in rd("shell/components/TrayIcon.qml"))
for f in ["WifiIcon", "SoundIcon", "BluetoothIcon", "BatteryIcon"]:
    t = rd("shell/components/%s.qml" % f)
    ok(f + " can be fitted, its strokes kept", "property bool fit: false" in t and "readonly property rect ink:" in t
       and re.search(r"strokeWidth: \d+(\.\d+)? \n", t) is None and "/ root.k" in t)
ok("a fitted battery is square", "implicitWidth: fit ? size : 26 * u" in rd("shell/components/BatteryIcon.qml"))
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0284-the-bars-icons-one-size.md"))
   and "0284-the-bars-icons-one-size.md" in rd("docs/adr/README.md"))
sys.exit(1 if fails else 0)
PY

shot=${BAR_ICONS_SHOT:-}
if [[ -z $shot ]]; then
    QML=
    for q in ${BAR_ICONS_QML:-} /usr/lib/qt6/bin/qml /usr/bin/qml6 /usr/lib/qt6/bin/qmlscene; do
        [[ -x $q ]] && { QML=$q; break; }
    done
    if [[ -z $QML ]] || ! command -v Xvfb >/dev/null; then
        if [[ ${BAR_ICONS_SKIP:-0} == 1 ]]; then
            echo "skip: no qml runtime or Xvfb for the drawn part"
            ((fail)) && { echo "shell bar icons: FAIL"; exit 1; }
            echo "shell bar icons: ok (files only)"
            exit 0
        fi
        echo "FAIL: needs Qt's qml runtime and Xvfb"
        exit 1
    fi
    work=$(mktemp -d)
    Xvfb :78 -screen 0 1280x200x24 -nolisten tcp >"$work/xvfb.log" 2>&1 &
    xvfb=$!
    trap 'kill "$xvfb" 2>/dev/null; rm -rf -- "$work"' EXIT
    for _ in $(seq 1 50); do
        [[ -S /tmp/.X11-unix/X78 ]] && break
        sleep 0.1
    done
    mkdir -p "$work/tests/fixtures/icons"
    ln -s "$ROOT/shell" "$work/shell"
    cp "$ROOT"/tests/fixtures/icons/{bar.qml,BarIconsSheet.qml} "$work/tests/fixtures/icons/"
    env DISPLAY=:78 QT_QPA_PLATFORM=xcb QT_SCALE_FACTOR=1 QT_FORCE_STDERR_LOGGING=1 QSG_RHI_BACKEND=opengl \
        timeout 30 "$QML" "$work/tests/fixtures/icons/bar.qml" >"$work/run.log" 2>&1
    shot=$work/tests/fixtures/icons/bar-icons.png
    if [[ ! -s $shot ]]; then
        echo "FAIL: the sheet was not drawn"
        cat "$work/run.log"
        exit 1
    fi
fi
python3 - "$shot" <<'PY' || fail=1
import struct, sys, zlib
def png(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos, idat, w = 8, b"", 0
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            w, h, depth, ctype = struct.unpack(">IIBB", body[:10])
            assert depth == 8 and ctype in (2, 6), (depth, ctype)
            bpp = 3 if ctype == 2 else 4
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    raw, rows, prev, i = zlib.decompress(idat), [], bytearray(w * bpp), 0
    for _ in range(h):
        f, line = raw[i], bytearray(raw[i + 1:i + 1 + w * bpp])
        i += 1 + w * bpp
        for x in range(len(line)):
            a = line[x - bpp] if x >= bpp else 0
            b, c = prev[x], prev[x - bpp] if x >= bpp else 0
            p = a + b - c
            pred = [0, a, b, (a + b) // 2, a if abs(p - a) <= abs(p - b) and abs(p - a) <= abs(p - c) else (b if abs(p - b) <= abs(p - c) else c)][f]
            line[x] = (line[x] + pred) & 255
        rows.append([line[x * bpp] for x in range(w)])  # red channel
        prev = line
    return w, h, rows
w, h, rows = png(sys.argv[1])
names = ["monitor", "bell", "bell-off", "moon", "coffee", "mic", "camera", "video", "play", "download",
         "Wi-Fi", "Wi-Fi off", "sound", "sound muted", "Bluetooth", "Bluetooth connected",
         "Bluetooth searching", "Bluetooth off", "battery", "battery charging"]
s, fails = 32, 0
cell = 2 * s
if w < cell * len(names):
    print(f"FAIL: the sheet is {w} px wide, not {cell * len(names)}")
    sys.exit(1)
size, left = {}, {}
for i, name in enumerate(names):
    xs, ys = [], []
    for y in range(cell):
        for x in range(i * cell, (i + 1) * cell):
            if rows[y][x] > 0x1A + 40:
                xs.append(x - i * cell)
                ys.append(y)
    if not xs:
        print(f"FAIL {name}: no ink")
        fails += 1
        continue
    lw, lh = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
    cx, cy = (max(xs) + min(xs)) / 2, (max(ys) + min(ys)) / 2
    size[name] = (lw, lh)
    left[name] = min(xs)
    if name == "Bluetooth searching":
        # The waves are on the right alone: the rune stays where it is
        # in the other states, its left edge and its middle across.
        centred = abs(min(xs) - left.get("Bluetooth", -9)) <= 1 and abs(cy - (s - 0.5)) <= 1.5
    else:
        centred = abs(cx - (s - 0.5)) <= 1.5 and abs(cy - (s - 0.5)) <= 1.5
    print(("ok   " if centred else "FAIL ") + f"{name}: {lw} x {lh} px, centre {cx:.1f}, {cy:.1f}")
    fails += not centred
# The shell's own icons fill one box (ADR 0284): as wide as the display
# icon, the widest line icon, and as tall as the fitted speaker, the row's
# height; each touches it on one side and none stands out of it.
bw, bh = size["monitor"][0], size["sound"][1]
for name in names[10:]:
    if name in size:
        lw, lh = size[name]
        if name.startswith("Bluetooth"):
            # Its ink is 15/16 of the box tall (s = 32: 30), whatever the
            # state; the faint smoothing at the rune's two sharp tips may
            # add a pixel at each end, never more than the box.
            good = abs(lh - round(s * 15 / 16)) <= 2 and lh <= s and lw <= s
            print(("ok   " if good else "FAIL ") + f"{name}: {lw} x {lh} px, {round(s * 15 / 16)} tall optically")
            fails += not good
            continue
        good = lw <= bw + 1 and lh <= bh + 1 and (lw >= bw - 1 or lh >= bh - 1)
        print(("ok   " if good else "FAIL ") + f"{name}: {lw} x {lh} px in the box of {bw} x {bh}")
        fails += not good
sys.exit(1 if fails else 0)
PY
if ((fail)); then echo "shell bar icons: FAIL"; exit 1; fi
echo "shell bar icons: ok"
