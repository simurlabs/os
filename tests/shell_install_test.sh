#!/usr/bin/env bash
# The Simurvan menu's Install section (ADR 0234), read from the files:
#  - the list (apps.json) is whole: seven sections, each with its apps,
#    and the menu has an entry for each section in the Install group;
#  - every package it names is in Arch's repositories on the pinned
#    snapshot (core.db and extra.db of the Arch Linux Archive; skipped,
#    saying so, when the archive cannot be reached);
#  - the page reads and changes nothing itself: the list is `simurvan apps
#    list --json`, the work `pkexec simurvan apps add|remove`, and those
#    subcommands exist in the CLI;
#  - the page is built only while open, its moving line stops with reduced
#    motion, and every key it names is handled.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import io, json, os, re, sys, tarfile, urllib.request
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p)).read()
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
try:
    actions = json.loads(rd("system/usr/share/simurvan/actions.json"))
except ValueError:
    actions = {"groups": [], "actions": []}
secs = [s["id"] for s in cat["sections"]]
ok("the list has its seven sections", secs == ["languages", "browsers", "development", "office", "media", "messaging", "fonts"])
ok("every section has apps", all(any(a["section"] == s for a in cat["apps"]) for s in secs))
ok("every app is in a section and has packages", all(a["section"] in secs and a["packages"] for a in cat["apps"]))
ok("the menu has the Install group", any(g["id"] == "install" for g in actions["groups"]))
entries = [a["id"] for a in actions["actions"] if a.get("group") == "install"]
ok("the Install group has one entry per section, in order", entries == ["menu:install:" + s for s in secs])

pkgs = sorted({p for a in cat["apps"] for p in a["packages"]})
snap = re.search(r"^SNAPSHOT=(\S+)", rd("packaging/snapshot.conf"), re.M)
url = re.search(r"^ARCHIVE_URL=(\S+)", rd("packaging/snapshot.conf"), re.M)
names = set()
reached = False
if snap and url:
    try:
        for repo in ("core", "extra"):
            data = urllib.request.urlopen(f"{url.group(1)}/{snap.group(1)}/{repo}/os/x86_64/{repo}.db", timeout=60).read()
            with tarfile.open(fileobj=io.BytesIO(data)) as t:
                for m in t.getmembers():
                    if m.isdir():
                        names.add(re.sub(r"-[^-]+-[^-]+$", "", m.name.strip("/")))
        reached = True
    except OSError as e:
        print(f"SKIP the packages on the snapshot: the archive cannot be reached ({e})")
if reached:
    missing = [p for p in pkgs if p not in names]
    ok(f"every package is on the snapshot {snap.group(1)} ({len(pkgs)} names)", not missing)
    if missing:
        print("  missing: " + " ".join(missing))

svc = rd("shell/services/Installs.qml")
view = rd("shell/launcher/InstallView.qml")
launcher = rd("shell/launcher/Launcher.qml")
main = rd("crates/simurvan-cli/src/main.rs")
ok("the list comes from simurvan apps list --json", '["simurvan", "apps", "list", "--json"]' in svc)
ok("the work runs through pkexec simurvan apps", '["pkexec", "simurvan", "apps", verb, id]' in svc)
ok("the CLI has apps list, add and remove", all(x in main for x in ("enum AppsCmd", "List {", "Add {", "Remove {")))
ok("nothing on the page runs a command or reads a file", not re.search(r"Process\s*\{|FileView|pacman", view))
ok("the page is built only while open", "active: Ui.menuPage.startsWith(\"install\")" in launcher)
ok("its moving line stops with reduced motion", "!Theme.reducedMotion" in view)
ok("one job at a time", "if (root.job !== null" in svc)
ok("Esc, Enter and the arrows are handled", all(k in view for k in ("Qt.Key_Escape", "Qt.Key_Return", "Qt.Key_Up", "Qt.Key_Down", "Qt.Key_Left", "Qt.Key_Right")))
ok("a password not given is said plainly", "126" in svc and "no password was given" in svc)

print(f"shell install: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
