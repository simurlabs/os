#!/usr/bin/env bash
# The Install page's one-colour marks and its Games section (ADR 0365):
#  - every app of the list has an "icon": a Simple Icons mark (CC0), the
#    app's own symbolic icon or a glyph drawn for Simurvan, each one plain
#    <path> under shell/assets/marks/, or letters as the last resort;
#    shell/components/Marks.js is what tools/marks.py makes of the SVGs,
#    and NOTICE.md names each SVG's source, version and licence;
#  - every row is one line: the mark on its 34 px tile at 19 px in the
#    text colour at 85 %, the name, the state; no description line, no
#    brand colour, no ring;
#  - Games comes after a gap below the other sections, its apps under the
#    small heads Launchers, Emulators and Tools; the games that run 32-bit
#    programs ask for the machine's 32-bit graphics drivers ("drivers32"),
#    and the page says so in one line naming the graphics;
#  - every Games package is in Arch's core, extra or multilib on the
#    pinned snapshot, or a recipe of packaging/ pinned by SHA-256.
#
#   tests/install_games_test.sh
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import io, json, os, re, subprocess, sys, tarfile, urllib.request
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

try:
    cat = json.loads(rd("system/usr/share/simurvan/apps.json"))
except ValueError:
    cat = {"sections": [], "apps": []}
apps = cat["apps"]
marks_js = rd("shell/components/Marks.js")
keys = set(re.findall(r'^    "([a-z]+:[a-z0-9-]+)": \[', marks_js, re.M))
notice = rd("shell/assets/marks/NOTICE.md")
base = os.path.join(root, "shell/assets/marks")
svgs = []
for kind in ("simple-icons", "symbolic", "glyph"):
    d = os.path.join(base, kind)
    if os.path.isdir(d):
        svgs += [f"{kind}/{n}" for n in sorted(os.listdir(d)) if n.endswith(".svg")]

ok("every app has an icon of a known kind", bool(apps) and all(re.fullmatch(r"(mark|symbolic|glyph):[a-z0-9-]+|letters:\S{1,3}", a.get("icon", "")) for a in apps))
ok("no app keeps the old letters field", not any("mark" in a for a in apps))
drawn = [a["icon"] for a in apps if not a.get("icon", "letters:").startswith("letters:")]
ok("every drawn icon is in Marks.js", bool(drawn) and all(i in keys for i in drawn))
letters = sorted(a["id"] for a in apps if a.get("icon", "").startswith("letters:"))
ok("letters only for the fonts; every app with a mark of its own wears it", letters == ["cascadia", "cjk", "firacode", "liberation"])
real = {a["id"]: a["icon"] for a in apps}
ok("ADR 0373: the language and app marks are their own (Rust, Zig, Ruby, PHP, Vivaldi, GIMP, Inkscape, Copilot CLI)",
   all(real.get(i) == f"mark:{m}" for i, m in [("rust", "rust"), ("zig", "zig"), ("ruby", "ruby"), ("php", "php"),
       ("vivaldi", "vivaldi"), ("gimp", "gimp"), ("inkscape", "inkscape"), ("copilot-cli", "githubcopilot")]))
ok("ADR 0373: a mark with a licence of its own is listed with it", all(f"| `simple-icons/{f}.svg` |" in notice and lic in notice
   for f, lic in [("rust", "CC-BY-SA-4.0"), ("ruby", "CC-BY-SA-2.5"), ("inkscape", "CC-BY-SA-3.0"), ("vivaldi", "CC-BY-4.0"), ("githubcopilot", "MIT")]))
ok("ADR 0373: each licence's terms ship with the marks: the CC legal code linked, MIT in full with its copyright",
   all(u in notice for u in ("creativecommons.org/licenses/by-sa/4.0/legalcode", "creativecommons.org/licenses/by-sa/3.0/legalcode",
       "creativecommons.org/licenses/by-sa/2.5/legalcode", "creativecommons.org/licenses/by/4.0/legalcode"))
   and "Copyright (c) 2026 GitHub Inc." in notice and "THE SOFTWARE IS PROVIDED \"AS IS\"" in notice)
ok("ADR 0373: no mark ships whose notice could not be read (Java keeps its glyph)", real.get("java") == "glyph:cup" and "openjdk" not in notice)
ok("ADR 0373: no glyph is left that no app wears", all(any(a.get("icon") == "glyph:" + g[:-4] for a in apps) for g in os.listdir(os.path.join(root, "shell/assets/marks/glyph"))))
ok("Marks.js is what tools/marks.py makes of the SVGs", subprocess.run([sys.executable, os.path.join(root, "tools/marks.py"), "--check"]).returncode == 0)
def arcs_spelt_out(js):
    # Every arc's seven numbers apart, its two flags each a lone 0 or 1:
    # Marks.js never leaves a flag glued to what follows ("a1 1 0 011 1").
    for d in re.findall(r'(?:true|false), "([^"]+)"\]', js):
        for seg in re.findall(r"[Aa]([^A-Za-z]*)", d):
            n = re.findall(r"[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?", seg)
            if len(n) % 7 or any(n[i] not in ("0", "1") for k in range(0, len(n), 7) for i in (k + 3, k + 4)):
                return False
    return True
ok("Marks.js spells every arc flag out on its own, for Qt's path parser", bool(keys) and arcs_spelt_out(marks_js))
ok("every mark is one plain path, no colour of its own", bool(svgs) and all(
    rd(f"shell/assets/marks/{s}").count("<path") == 1 and not re.search(r"fill=\"#|fill:\s*#|<g\b|transform=|style=", rd(f"shell/assets/marks/{s}")) for s in svgs))
ok("NOTICE.md names every SVG", bool(svgs) and all(f"`{s}`" in notice for s in svgs))
ok("Simple Icons marks are from one pinned release, CC0", "simple-icons 16.42.0" in notice and "CC0-1.0" in notice)
si_used = sorted(s for s in svgs if s.startswith("simple-icons/"))
_licensed = [s for s in si_used if f"| `{s}` |" in notice.split("under their own licences")[-1]]
ok("ADR 0373: every Simple Icons mark with a licence of its own is listed apart with that licence, the rest are CC0",
   set(s.split("/")[1][:-4] for s in _licensed) == {"vivaldi", "gimp", "inkscape", "rust", "zig", "ruby", "php", "githubcopilot"})
ok("the drawn glyphs are Simurvan's own, nothing copied", all(not re.search(r"phosphor|fontawesome|material", rd(f"shell/assets/marks/{s}"), re.I) for s in svgs) and "drawn for Simurvan" in notice)
ok("every mark in the folder is used by an app", sorted(i for i in keys) == sorted(set(drawn)))
sys.path.insert(0, os.path.join(root, "tools"))
try:
    import marks as marks_py
    def ys(d):
        return [p[1] for p in marks_py.points(d)]
    # SVG reflects the last control point only for S after C or S, and
    # for T after Q or T; otherwise the current point is the control
    # point. Each of these lies on y >= 0 when read so.
    curves_ok = (min(ys("M0 0 Q10 10 20 0 S30 0 40 0")) == 0
                 and min(ys("M0 0 C0 10 20 10 20 0 T40 0")) == 0
                 and min(ys("M0 0 Q10 10 20 0 T40 0")) < 0
                 and min(ys("M0 0 C0 10 20 10 20 0 S40 0 40 0")) < 0
                 and min(ys("M0 0 Q10 10 20 0 L30 0 T40 0")) == 0)
except Exception as e:  # noqa: BLE001
    print(f"  marks.py: {e}")
    curves_ok = False
ok("tools/marks.py reflects a control point only after a curve of the same kind (S after C/S, T after Q/T)", curves_ok)

view = rd("shell/launcher/install/InstallView.qml")
mark = rd("shell/components/Mark.qml")
ok("Mark.qml fills the path with one colour, fitted to its own box", "Marks.get(root.name)" in mark and "fillColor: root.color" in mark and "ShapePath.WindingFill" in mark and "ShapePath.OddEvenFill" in mark)
ok("ADR 0373: an app's row shows its mark bare at 24 px, no tile behind it, in the text's colour when lit",
   re.search(r"Mark \{[^}]*name: [^}]*\.icon[^}]*size: 24[^}]*color: entry\.lit \? Theme\.text : Theme\.subtext", view, re.S) is not None
   and "color: row.chosen ? Theme.glassHover : Theme.raised" not in view)
ok("ADR 0373: one light on the rows, and the row the pointer comes onto is the chosen one",
   "readonly property bool lit: row.chosen && (Ui.keysShown || itemMouse.containsMouse)" in view
   and "enabled: itemMouse.containsMouse\n                                    function onRealMove() {\n                                        if (Ui.keysShown || root.sel === row.index)\n                                            return;" in view
   and "onContainsMouseChanged" not in view)
ok("ADR 0373: when a row's button has the keys, the pointer's choice takes them along, so Enter acts on the lit row",
   "const onButton = root.Window.activeFocusItem?.isRowAction === true;\n                                        root.sel = row.index;" in view
   and "const it = onButton ? list.itemAtIndex(row.index) : null;\n                                        if (it && it.button)\n                                            it.button.forceActiveFocus();" in view
   and "root.backToRow();\n                                    }" not in view)
# A wide mark is drawn boost times larger than a square one; its item is
# as wide as that drawing, so the layer it is smoothed in never cuts it.
boost = re.search(r"readonly property real boost: root\.boxW > root\.boxH \* 1\.25 \? ([0-9.]+) : 1", mark)
wide = [k for k, b in re.findall(r'^    "([a-z]+:[a-z0-9-]+)": \[\[[-0-9.e]+, [-0-9.e]+, ([-0-9.e]+, [-0-9.e]+)\]', marks_js, re.M)
        if (lambda w, h: float(w) > float(h) * 1.25)(*b.split(", "))]
# The smoothing layer holds the drawing alone: letters (php at a wide
# font) may draw past the item and are never cut by it.
ok("the layer is on the drawing alone, never on the letters", re.search(r"^    layer\.", mark, re.M) is None
   and re.search(r"^    Item \{\n        id: drawing\n(?:        .*\n)*?        layer\.enabled: GraphicsInfo\.api !== GraphicsInfo\.Software\n(?:        .*\n|\n|            .*\n)*?        Shape \{", mark, re.M) is not None
   and mark.index("id: drawing") < mark.index("Shape {") < mark.index("Text {"))
ok("a wide mark's item is as wide as its boosted drawing (the layer never cuts its edges)", boost is not None and float(boost.group(1)) > 1 and bool(wide)
   and "implicitWidth: Math.ceil(root.size * root.boost)" in mark and "implicitHeight: root.size" in mark)
ok("every row is one line, 48 px (a small head and a note lower)", 'height: modelData.kind === "head" ? 30 : modelData.kind === "note" ? 36 : 48' in view and "oneLine" not in view)
ok("no description line on any row", "face.about" not in view and "parts.push(face.about)" not in view)
ok("no keyboard ring on a row (one light: the soft fill)", "border.color: Theme.accent\n                                    border.width: 2" not in view)

secs = [s["id"] for s in cat["sections"]]
ok("Games comes after a gap, then AI last (ADR 0366)", secs[-2:] == ["games", "ai"] and [s.get("apart", False) for s in cat["sections"]] == [False] * (len(secs) - 2) + [True, False])
games = [a for a in apps if a["section"] == "games"]
groups = []
for a in games:
    if not groups or groups[-1] != a.get("group"):
        groups.append(a.get("group"))
ok("Games' apps sit under Launchers, Emulators and Tools, in that order", groups == ["Launchers", "Emulators", "Tools"])
ids = [a["id"] for a in games]
ok("Games has Steam, Heroic, Lutris, Prism Launcher, RetroArch, Dolphin, PPSSPP and Wine", all(i in ids for i in ("steam", "heroic", "lutris", "prismlauncher", "retroarch", "dolphin", "ppsspp", "wine")))
ok("a game that runs 32-bit programs asks for the 32-bit graphics drivers", all("drivers32" in a.get("needs", []) for a in games if a["id"] in ("steam", "lutris", "wine")))
ok("an app with drivers32, vulkan32 or a lib32 package is for x86_64 only (aarch64 has no multilib)", all(a.get("arch") == ["x86_64"] for a in apps if a.get("needs") or any(p.startswith("lib32-") for p in a["packages"])))
ok("only drivers32 and vulkan32 are needs", all(set(a.get("needs", [])) <= {"drivers32", "vulkan32"} for a in apps))
ok("DuckStation (not redistributable) is left out", "duckstation" not in ids)
ok("the page draws the small heads of a section", 'kind: "head", text: a.group' in view or "kind: \"head\", text: g" in view)
ok("the page says once what the first game adds", "Installs.drivers32" in view and "The first game also adds 32-bit graphics drivers" in view)
ok("the line shows whenever a driver package is added, named graphics or not (lib32-mesa alone, NVIDIA 580)", "drivers32.packages.length > 0" in view and 'root.graphics32 !== "" ? " for your " + root.graphics32 : ""' in view)
ok("Steam asks for the machine's own 32-bit Vulkan driver (vulkan32)", any(a["id"] == "steam" and "vulkan32" in a.get("needs", []) for a in apps))
ok("the rail opens a gap above the first section apart", "info.apart" in view)

svc = rd("shell/services/Installs.qml")
ok("the list's drivers32 reaches the page", "root.drivers32 = d.drivers32" in svc)
src = rd("crates/simurvan-cli/src/apps.rs")
ok("the CLI resolves drivers32 from the machine's own 64-bit drivers", all(x in src for x in ('("vulkan-radeon", "lib32-vulkan-radeon"', '("vulkan-intel", "lib32-vulkan-intel"', '("nvidia-utils", "lib32-nvidia-utils"', '("mesa", "lib32-mesa"')))

actions = json.loads(rd("system/usr/share/simurvan/actions.json") or '{"actions": []}')
ok("the menu has an Install entry for Games", any(a["id"] == "menu:install:games" for a in actions["actions"]))

ours = {}
pk = os.path.join(root, "packaging")
for n in os.listdir(pk):
    p = os.path.join(pk, n, "PKGBUILD")
    if os.path.isfile(p):
        t = open(p, encoding="utf-8").read()
        m = re.search(r"^pkgname=(\S+)", t, re.M)
        if m:
            ours[m.group(1)] = t
gpk = sorted({p for a in games for p in a["packages"]})
ok("Heroic is our own recipe, pinned by SHA-256", "heroic-games-launcher" in ours and re.search(r"^sha256sums=\('[0-9a-f]{64}'", ours.get("heroic-games-launcher", ""), re.M) is not None)
ok("an app with a recipe of ours built for x86_64 only says so (Heroic)", all(a.get("arch") == ["x86_64"] for a in apps if any(re.search(r"^arch=\(x86_64\)", ours.get(p, ""), re.M) for p in a["packages"])) and any(a["id"] == "heroic" and a.get("arch") == ["x86_64"] for a in apps))
snap = re.search(r"^SNAPSHOT=(\S+)", rd("packaging/snapshot.conf"), re.M)
url = re.search(r"^ARCHIVE_URL=(\S+)", rd("packaging/snapshot.conf"), re.M)
names = set()
reached = False
if snap and url:
    try:
        for repo in ("core", "extra", "multilib"):
            data = urllib.request.urlopen(f"{url.group(1)}/{snap.group(1)}/{repo}/os/x86_64/{repo}.db", timeout=60).read()
            with tarfile.open(fileobj=io.BytesIO(data)) as t:
                for m in t.getmembers():
                    if m.isdir():
                        names.add(re.sub(r"-[^-]+-[^-]+$", "", m.name.strip("/")))
        reached = True
    except OSError as e:
        print(f"SKIP the Games packages on the snapshot: the archive cannot be reached ({e})")
if reached:
    missing = [p for p in gpk if p not in names and p not in ours]
    ok(f"every Games package is on the snapshot {snap.group(1)} or our own recipe ({len(gpk)} names)", not missing)
    if missing:
        print("  missing: " + " ".join(missing))
    for d in ("lib32-vulkan-radeon", "lib32-vulkan-intel", "lib32-nvidia-utils", "lib32-mesa"):
        ok(f"{d} is on the snapshot", d in names)

print(f"install games: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
