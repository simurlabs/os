#!/usr/bin/env bash
# Tokyo Night (ADR 0285): a built-in theme with three pictures drawn for it.
#  1. its folder: colors.toml named tokyo-night, three pictures in order;
#  2. it is built in everywhere the built-in themes are listed;
#  3. each picture is a true 4K JPEG (3840 x 2160) with full colour
#     resolution (4:4:4), read from the file's own frame header;
#  4. the scripts that draw them are kept beside the theme's record.
#
#   tests/theme_tokyo_night_test.sh [ROOT]
set -uo pipefail
ROOT=${1:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, struct, sys
root = sys.argv[1]
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)
def rd(p):
    return open(os.path.join(root, p)).read()

d = os.path.join(root, "themes/tokyo")
ok("the theme's folder", os.path.isfile(os.path.join(d, "colors.toml")))
colors = rd("themes/tokyo/colors.toml") if os.path.isfile(os.path.join(d, "colors.toml")) else ""
ok("named tokyo, Tokyo Night, dark", 'name = "tokyo"' in colors and 'display_name = "Tokyo Night"' in colors and 'variant = "dark"' in colors)
pics = ["1-tokyo-sunset.jpg", "2-tokyo-swirl.jpg", "3-tokyo-road.jpg"]
have = sorted(os.listdir(os.path.join(d, "wallpapers"))) if os.path.isdir(os.path.join(d, "wallpapers")) else []
ok("three pictures, in order", have == pics)

lib = rd("crates/simurvan-theme/src/lib.rs")
ok("built in", '"../../../themes/tokyo/colors.toml"' in lib)
ok("its pictures listed", re.search(r'"1-tokyo-sunset\.jpg",\s*"2-tokyo-swirl\.jpg",\s*"3-tokyo-road\.jpg"', lib) is not None)
ok("the Themes page offers it", '"tokyo",' in rd("crates/simurvan-cli/src/appearance_panel.rs"))
ok("the package renders it", re.search(r"for t in [a-z ]*\btokyo\b", rd("packaging/stage.sh")) is not None)

def jpeg(path):
    """(width, height, sampling of each component) from the frame header."""
    data = open(path, "rb").read()
    assert data[:2] == b"\xff\xd8", "not a JPEG"
    i = 2
    while i < len(data):
        if data[i] != 0xFF:
            i += 1
            continue
        m = data[i + 1]
        if m in (0xD8, 0x01) or 0xD0 <= m <= 0xD7:
            i += 2
            continue
        n = struct.unpack(">H", data[i + 2:i + 4])[0]
        if m in (0xC0, 0xC1, 0xC2):
            h, w = struct.unpack(">HH", data[i + 5:i + 9])
            nc = data[i + 9]
            samp = [data[i + 10 + 3 * k + 1] for k in range(nc)]
            return w, h, samp
        i += 2 + n
    raise ValueError("no frame header")

for p in pics:
    f = os.path.join(d, "wallpapers", p)
    if not os.path.isfile(f):
        ok(p + ": there", False)
        continue
    w, h, samp = jpeg(f)
    ok(f"{p}: 3840 x 2160 ({w} x {h})", (w, h) == (3840, 2160))
    ok(f"{p}: full colour resolution, 4:4:4", len(samp) == 3 and all(s == 0x11 for s in samp))
    ok(f"{p}: under 2 MB", os.path.getsize(f) < 2 * 1024 * 1024)
tools = os.path.join(root, "tools/wallpapers/tokyo")
ok("the scripts that draw them are kept", all(os.path.isfile(os.path.join(tools, s)) for s in ("common.py", "sunset.py", "swirl.py", "road.py", "README.md")))
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0285-tokyo-night.md")) and "0285-tokyo-night.md" in rd("docs/adr/README.md"))
print(f"tokyo night: {'FAIL' if fails else 'ok'} ({len(fails)} failed)")
sys.exit(1 if fails else 0)
PY
