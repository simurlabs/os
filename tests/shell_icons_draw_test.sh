#!/usr/bin/env bash
# simurvan:lane arch
# The shell's icons draw, and draw smooth (ADR 0262): the real components
# (Icon, WifiIcon, SimurghMark) in a window, grabbed on their first frame,
# on the GPU path (Mesa's GL under Xvfb) and on the software scene graph.
# Each of the twelve cells must have ink (no blank icon), and its edges must
# have partial pixels (antialiasing), never only full ink on whole pixels.
#
#   tests/shell_icons_draw_test.sh [SHELL_ROOT]
#
# Needs Qt Quick's qml runtime (or qmlscene), Xvfb and Mesa; CI runs it in
# the Quickshell shell job. ICONS_DRAW_SKIP=1 skips where they are missing.
set -uo pipefail
ROOT=${1:-$(cd "$(dirname "$0")/.." && pwd)}
QML=
for q in ${ICONS_QML:-} /usr/lib/qt6/bin/qml /usr/bin/qml6 /usr/lib/qt6/bin/qmlscene; do
    [[ -x $q ]] && { QML=$q; break; }
done
if [[ -z $QML ]] || ! command -v Xvfb >/dev/null; then
    [[ ${ICONS_DRAW_SKIP:-0} == 1 ]] && { echo "skip: no qml runtime or Xvfb"; exit 0; }
    echo "FAIL: needs Qt's qml runtime and Xvfb"
    exit 1
fi
work=$(mktemp -d)
Xvfb :77 -screen 0 1024x768x24 -nolisten tcp >"$work/xvfb.log" 2>&1 &
xvfb=$!
trap 'kill "$xvfb" 2>/dev/null; [[ -n ${ICONS_DRAW_KEEP:-} ]] && cp "$work"/*.png "$ICONS_DRAW_KEEP"/ 2>/dev/null; rm -rf -- "$work"' EXIT
for _ in $(seq 1 50); do
    [[ -S /tmp/.X11-unix/X77 ]] && break
    sleep 0.1
done
[[ -S /tmp/.X11-unix/X77 ]] || { echo "FAIL: Xvfb did not start"; cat "$work/xvfb.log"; exit 1; }
mkdir -p "$work/tests/fixtures/icons"
ln -s "$ROOT/shell" "$work/shell"
cp "$ROOT/tests/fixtures/icons/draw.qml" "$work/tests/fixtures/icons/draw.qml"
fixture=$work/tests/fixtures/icons/draw.qml
fail=0
for mode in gpu software; do
    # Qt built with journald writes its log there when stderr is no
    # terminal; the fixture says which path it drew on through that log.
    env=(DISPLAY=:77 QT_QPA_PLATFORM=xcb QT_SCALE_FACTOR=1 QT_FORCE_STDERR_LOGGING=1)
    if [[ $mode == software ]]; then
        env+=(QT_QUICK_BACKEND=software)
    else
        env+=(QSG_RHI_BACKEND=opengl)
    fi
    rm -f "$work/tests/fixtures/icons/drawn.png"
    env "${env[@]}" QT_DEBUG_PLUGINS="${ICONS_DRAW_DEBUG:-0}" timeout 30 "$QML" "$fixture" >"$work/$mode.log" 2>&1
    rc=$?
    mv -f "$work/tests/fixtures/icons/drawn.png" "$work/$mode.png" 2>/dev/null
    if ! grep -q "icons-draw api $mode" "$work/$mode.log"; then
        echo "FAIL $mode: the fixture did not draw on the $mode path ($QML exit $rc)"
        cat "$work/$mode.log"
        fail=1
        continue
    fi
    python3 - "$work/$mode.png" "$mode" <<'PY' || fail=1
import struct, sys, zlib
path, mode = sys.argv[1], sys.argv[2]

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

w, h, rows = png(path)
bg, fg = 0x1A, 0xE8
fails = 0
for cell in range(12):
    x0 = 6 + cell * 32
    # Smooth is judged on the edge (ADR 0268: a filled icon has a solid
    # inside): of the ink pixels that touch the background, at least a
    # third are partial; drawn with no antialiasing, none are. Partial
    # pixels inside the ink are not counted.
    ink = partial = edge = 0
    def lit(x, y):
        return 0 <= x < w and 0 <= y < h and rows[y][x] > bg + 12
    for y in range(6, 26):
        for x in range(x0, min(x0 + 20, w)):
            v = rows[y][x]
            if v > bg + 12:
                ink += 1
                if not all(lit(x + dx, y + dy) for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                    edge += 1
                    # Only a partial pixel on the edge is antialiasing.
                    if v < fg - 24:
                        partial += 1
    smooth = edge and partial / edge >= 0.33
    ok = ink >= 12 and smooth
    print(("ok   " if ok else "FAIL ") + f"{mode} cell {cell + 1}: ink {ink} px, edge {edge} px, partial on the edge {partial} px")
    fails += not ok
sys.exit(1 if fails else 0)
PY
done
if ((fail)); then echo "shell icons draw: FAIL"; exit 1; fi
echo "shell icons draw: ok (GPU and software, 12 icons each)"
