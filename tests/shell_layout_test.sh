#!/usr/bin/env bash
# The shell's files are laid out by section (ADR 0352), read from the files:
#  - every panel page is its own folder, shell/panels/<page>/, holding
#    <Page>Page.qml (the file the panel's Loader builds from Ui.page) and a
#    section.json; nothing is left in the old shell/panels/pages/;
#  - every menu page is its own folder, shell/launcher/<page>/, holding its
#    view and a section.json; only Launcher.qml and the keys every picker
#    shares stay in shell/launcher/ itself;
#  - widgets one section alone uses live in that section's folder;
#  - section.json is the same small manifest everywhere: name (its folder),
#    version 1, owner Simurvan, entry (a file in the folder), description;
#    nothing reads it at run time;
#  - every import (qs.<dir> modules, relative files and folders), every
#    Loader or image source, Qt.resolvedUrl and shellPath literal resolves
#    to a file; every shell type a file uses is in its own folder or in a
#    folder it imports;
#  - every shell/... file path named by tests, CI, packaging, the system
#    tree and the Rust crates exists.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import glob, json, os, re, sys
root = sys.argv[1]
shell = os.path.join(root, "shell")
passed = [0]
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
def rd(p):
    try:
        return open(p, encoding="utf-8", errors="replace").read()
    except OSError:
        return ""
def rel(p):
    return os.path.relpath(p, root)

PANELS = ["about", "battery", "bluetooth", "calendar", "display", "firmware",
          "keyboard", "keys", "media", "notifications", "power", "project",
          "sound", "time", "updates", "wifi"]
LAUNCHER = {
    "appearance": ("AppearanceView.qml", ["ThemeRoom.qml"]),
    "bar": ("BarView.qml", []),
    "catalog": ("CatalogView.qml", []),
    "channel": ("ChannelView.qml", []),
    "clipboard": ("ClipboardView.qml", ["KindTile.qml"]),
    "defaults": ("DefaultsView.qml", []),
    "emoji": ("EmojiView.qml", []),
    "fonts": ("FontsView.qml", []),
    "install": ("InstallView.qml", []),
    "keyboard": ("KeyboardView.qml", []),
    "layouts": ("LayoutsView.qml", []),
    "pointer": ("PointerView.qml", []),
    "symbols": ("SymbolsView.qml", []),
    "system": ("SystemView.qml", ["SysListView.qml", "SystemRow.qml",
                                  "SystemLists.js", "FingerprintRoom.qml"]),
}
SECTION_WIDGETS = {"wifi": ["WifiRow.qml", "BandChoice.qml", "SignInCard.qml"]}

# 1. Panel sections.
for p in PANELS:
    d = os.path.join(shell, "panels", p)
    entry = p[0].upper() + p[1:] + "Page.qml"
    ok("panels/%s/ holds %s" % (p, entry), os.path.isfile(os.path.join(d, entry)))
    ok("panels/%s/ has section.json" % p, os.path.isfile(os.path.join(d, "section.json")))
for p, files in SECTION_WIDGETS.items():
    for f in files:
        ok("panels/%s/ holds its own %s" % (p, f), os.path.isfile(os.path.join(shell, "panels", p, f)))
        ok("components/ no longer holds %s" % f, not os.path.exists(os.path.join(shell, "components", f)))
ok("shell/panels/pages/ is gone", not os.path.exists(os.path.join(shell, "panels", "pages")))
loose = sorted(os.path.basename(f) for f in glob.glob(os.path.join(shell, "panels", "*.*")))
ok("only Panel.qml sits in panels/ itself (%s)" % loose, loose == ["Panel.qml"])
panel = rd(os.path.join(shell, "panels", "Panel.qml"))
ok("the panel builds <page>/<Page>Page.qml",
   'Qt.resolvedUrl(Ui.page + "/" + Ui.page.charAt(0).toUpperCase() + Ui.page.slice(1) + "Page.qml")' in panel)
ui_pages = re.search(r'readonly property var pages: \[(.*)\]', rd(os.path.join(shell, "services", "Ui.qml")))
ok("every page Ui.pages lists has its folder", ui_pages is not None and sorted(re.findall(r'"([a-z]+)"', ui_pages.group(1))) == sorted(PANELS))
dirs = sorted(d for d in os.listdir(os.path.join(shell, "panels")) if os.path.isdir(os.path.join(shell, "panels", d)))
ok("every panel folder is a known page (%s)" % dirs, dirs == sorted(PANELS))

# 2. Menu sections.
for p, (entry, extra) in LAUNCHER.items():
    d = os.path.join(shell, "launcher", p)
    for f in [entry, "section.json"] + extra:
        ok("launcher/%s/ holds %s" % (p, f), os.path.isfile(os.path.join(d, f)))
loose = sorted(os.path.basename(f) for f in glob.glob(os.path.join(shell, "launcher", "*.*")))
ok("only Launcher.qml and PickerKeys.qml sit in launcher/ itself (%s)" % loose,
   loose == ["Launcher.qml", "PickerKeys.qml"])
dirs = sorted(d for d in os.listdir(os.path.join(shell, "launcher")) if os.path.isdir(os.path.join(shell, "launcher", d)))
ok("every launcher folder is a known page (%s)" % dirs, dirs == sorted(LAUNCHER))

# 3. Manifests.
manifests = sorted(glob.glob(os.path.join(shell, "**", "section.json"), recursive=True))
ok("one section.json per section (%d)" % len(manifests), len(manifests) == len(PANELS) + len(LAUNCHER))
for m in manifests:
    d = os.path.dirname(m)
    try:
        j = json.load(open(m, encoding="utf-8"))
    except (OSError, ValueError) as e:
        ok("%s is valid JSON (%s)" % (rel(m), e), False)
        continue
    good = (isinstance(j, dict)
            and sorted(j) == ["description", "entry", "name", "owner", "version"]
            and j["name"] == os.path.basename(d)
            and j["version"] == 1
            and j["owner"] == "Simurvan"
            and isinstance(j["description"], str) and 0 < len(j["description"]) <= 120
            and isinstance(j["entry"], str) and "/" not in j["entry"]
            and os.path.isfile(os.path.join(d, j["entry"])))
    ok("%s: name, version 1, owner, entry that exists, description" % rel(m), good)
ok("nothing in the shell reads section.json at run time",
   not any("section.json" in rd(f) for f in glob.glob(os.path.join(shell, "**", "*.qml"), recursive=True)
           + glob.glob(os.path.join(shell, "**", "*.js"), recursive=True)))

# 4. Every reference inside the shell resolves.
qml = sorted(glob.glob(os.path.join(shell, "**", "*.qml"), recursive=True))
js = sorted(glob.glob(os.path.join(shell, "**", "*.js"), recursive=True))
types = {}
for f in qml:
    types.setdefault(os.path.basename(f)[:-4], []).append(os.path.dirname(f))
def strip_comments(s):
    s = re.sub(r"/\*.*?\*/", "", s, flags=re.S)
    return re.sub(r"(?m)^\s*//.*$", "", s)
broken = []
missing_type = []
for f in qml + js:
    here = os.path.dirname(f)
    s = strip_comments(rd(f))
    imported = [here]
    for m in re.finditer(r'(?m)^\s*import\s+qs\.([\w.]+)', s):
        d = os.path.join(shell, *m.group(1).split("."))
        if os.path.isdir(d):
            imported.append(d)
        else:
            broken.append("%s: import qs.%s" % (rel(f), m.group(1)))
    for m in re.finditer(r'(?m)^\s*(?:import|\.import)\s+"([^"]+)"', s):
        t = os.path.normpath(os.path.join(here, m.group(1)))
        if not os.path.exists(t):
            broken.append("%s: import \"%s\"" % (rel(f), m.group(1)))
        elif os.path.isdir(t):
            imported.append(t)
    for m in re.finditer(r'(?:source|Qt\.resolvedUrl\(|createComponent\()\s*:?\s*"([^"]+\.(?:qml|png|svg|js))"', s):
        if not os.path.exists(os.path.normpath(os.path.join(here, m.group(1)))):
            broken.append("%s: \"%s\"" % (rel(f), m.group(1)))
    for m in re.finditer(r'shellPath\("([^"]+)"\)', s):
        if not os.path.exists(os.path.join(shell, m.group(1))):
            broken.append("%s: shellPath(\"%s\")" % (rel(f), m.group(1)))
    if f.endswith(".qml"):
        own = os.path.basename(f)[:-4]
        inline = set(re.findall(r"(?m)^\s*component\s+(\w+)\s*:", s))
        for t, where in types.items():
            if t == own or t in inline:
                continue
            if re.search(r"(?<![\w.])" + t + r"\s*\{", s) or re.search(r"(?:sourceComponent|component)\s*:\s*" + t + r"\b", s):
                if not any(w in imported for w in where):
                    missing_type.append("%s uses %s" % (rel(f), t))
ok("every import, source and shellPath in the shell resolves%s" % (": " + "; ".join(broken) if broken else ""), not broken)
ok("every shell type a file uses is in its folder or one it imports%s" % (": " + "; ".join(missing_type) if missing_type else ""), not missing_type)

# 5. Every shell/... file path named outside the shell exists.
outside = (glob.glob(os.path.join(root, "tests", "**", "*"), recursive=True)
           + [os.path.join(root, ".github", "workflows", "ci.yml")]
           + glob.glob(os.path.join(root, "packaging", "**", "*"), recursive=True)
           + glob.glob(os.path.join(root, "system", "**", "*"), recursive=True)
           + glob.glob(os.path.join(root, "crates", "**", "*.rs"), recursive=True)
           + [os.path.join(root, "docs", "ARCHITECTURE.md"), os.path.join(root, "docs", "CONFIG.md")])
stale = []
for f in outside:
    if not os.path.isfile(f) or f.endswith((".png", ".svg", ".ttf", ".otf", ".pkg.tar.zst")):
        continue
    s = rd(f)
    for m in re.finditer(r'(?:(?<![\w/.-])shell|\$S)/((?:[\w-]+/)*[\w-]+\.(?:qml|json|js))(?!\w)', s):
        p = "shell/" + m.group(1)
        before = s[max(0, m.start() - 60):m.start()]
        # A path named to say it is gone, or the installed tree.
        if "not os.path.exists(" in before or "/share/simurvan/" in before[-20:]:
            continue
        if not os.path.exists(os.path.join(root, p)):
            stale.append("%s: %s" % (rel(f), p))
stale = sorted(set(stale))
ok("every shell/... path in tests, CI, packaging, system and crates exists%s" % (": " + "; ".join(stale[:40]) if stale else ""), not stale)

print("%d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
