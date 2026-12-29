#!/usr/bin/env bash
# The Simurvan menu's Install section (ADR 0234), read from the files:
#  - the list (apps.json) is whole: nine sections (Games after a gap,
#    ADR 0365, then AI, ADR 0366), each with its apps,
#    and the menu has an entry for each section in the Install group;
#  - every package it names is in Arch's repositories on the pinned
#    snapshot (core.db, extra.db and multilib.db of the Arch Linux
#    Archive; skipped, saying so, when the archive cannot be reached) or
#    a recipe of packaging/ (Heroic, ADR 0365); a vendor app's depends
#    too (ADR 0366);
#  - the page reads and changes nothing itself: the list is `simurvan apps
#    list --json`, the work `pkexec simurvan apps add|remove`, and those
#    subcommands exist in the CLI;
#  - the page is built only while open, its moving line stops with reduced
#    motion, and every key it names is handled;
#  - any package of the enabled repositories (ADR 0258): the Install tab is
#    the page, whose field searches the list's apps and then
#    `simurvan apps search --json`; a package's install or removal is
#    `pkexec simurvan apps add|remove --package` after `simurvan apps info
#    --json` said what comes or leaves; Installed by you is `simurvan apps
#    mine --json`; offline, no package list yet and a running pacman are
#    said; the wait for the password can be called off; the CLI has the
#    commands and docs/CLI.md a row for each.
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
ok("the list has its nine sections", secs == ["languages", "browsers", "development", "office", "media", "messaging", "fonts", "games", "ai"])
ok("every section has apps", all(any(a["section"] == s for a in cat["apps"]) for s in secs))
ok("every app is in a section and has packages or a vendor recipe (ADR 0366)", all(a["section"] in secs and (a["packages"] or a.get("vendor")) for a in cat["apps"]))
ok("the menu has the Install group", any(g["id"] == "install" for g in actions["groups"]))
entries = [a["id"] for a in actions["actions"] if a.get("group") == "install"]
ok("the Install group has one entry per section, in order", entries == ["menu:install:" + s for s in secs])

pkgs = sorted({p for a in cat["apps"] for p in a["packages"] + (a.get("vendor") or {}).get("depends", [])})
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
        print(f"SKIP the packages on the snapshot: the archive cannot be reached ({e})")
if reached:
    ours = set()
    for n in os.listdir(os.path.join(root, "packaging")):
        m = re.search(r"^pkgname=(\S+)", rd(f"packaging/{n}/PKGBUILD"), re.M)
        if m:
            ours.add(m.group(1))
    missing = [p for p in pkgs if p not in names and p not in ours]
    ok(f"every package is on the snapshot {snap.group(1)} or our own recipe ({len(pkgs)} names)", not missing)
    if missing:
        print("  missing: " + " ".join(missing))

svc = rd("shell/services/Installs.qml")
view = rd("shell/launcher/install/InstallView.qml")
launcher = rd("shell/launcher/Launcher.qml")
main = rd("crates/simurvan-cli/src/main.rs")
ok("the list comes from simurvan apps list --json", '["simurvan", "apps", "list", "--json"]' in svc)
ok("the work runs through pkexec simurvan apps", '["pkexec", "simurvan", "apps", "add", id]' in svc and '["pkexec", "simurvan", "apps", "remove", id]' in svc)
ok("the CLI has apps list, add and remove", all(x in main for x in ("enum AppsCmd", "List {", "Add {", "Remove {")))
ok("nothing on the page runs a command or reads a file", not re.search(r"Process\s*\{|FileView|pacman", view))
ok("the page is built only while open", "active: Ui.menuPage.startsWith(\"install\")" in launcher)
ok("its moving line stops with reduced motion", "!Theme.reducedMotion" in view)
ok("one job at a time", "if (root.job !== null)" in svc)
ok("Esc, Enter and the arrows are handled", all(k in view for k in ("Qt.Key_Escape", "Qt.Key_Return", "Qt.Key_Up", "Qt.Key_Down", "Qt.Key_Left", "Qt.Key_Right")))
ok("a password not given is said plainly", "126" in svc and "no password was given" in svc)

cli_doc = rd("docs/CLI.md")
ok("the Install tab is its page", 'if (id === "install" && !Ui.menuPage.startsWith("install"))' in launcher and 'Ui.menuPage = "install";' in launcher)
ok("the page searches the list's apps, then the repositories", "Installs.match(root.words)" in view and 'kind: "head", text: "Packages"' in view and '["simurvan", "apps", "search", "--json", "--limit", "40", "--"]' in svc)
ok("a package's change is asked about first, then runs through pkexec", '["simurvan", "apps", "info", "--json", "--", name]' in svc and '["pkexec", "simurvan", "apps", verb, "--package", i.name]' in svc and "Installs.ask(" in view and "Installs.confirm()" in view)
ok("Installed by you lists what the person installed", '["simurvan", "apps", "mine", "--json"]' in svc and '"Installed by you"' in view)
ok("offline, no package list and a running pacman are said", all(x in view for x in ("You are offline", "not downloaded yet", "i.busy")))
ok("the wait for the password can be called off, nothing else", "readonly property bool cancellable: root.job !== null && root.waiting" in svc and "Installs.cancel()" in view)
ok("a refusal says why (Simurvan's own, needed by another)", "!adding && !i.removable ? i.why" in view)
ok("the CLI has apps search, info, mine, index and --package", all(x in main for x in ("Search {", "Info {", "Mine {", "Index {", "package: bool")))
ok("docs/CLI.md has a row for each new command", all(x in cli_doc for x in ("`simurvan apps search WORD... [--json] [--limit N]`", "`simurvan apps info PACKAGE [--json]`", "`simurvan apps mine [--json]`", "`simurvan apps index [--system]`", "`simurvan apps add --package PACKAGE...`", "`simurvan apps remove --package PACKAGE...`")))
ok("right to left: every text of the page mirrors its alignment", view.count("horizontalAlignment: Text.AlignLeft") >= 8)

# ADR 0367: work put off to after this frame dies with the page. Qt.callLater
# ran it on a page already gone (CI: "TypeError: Property 'indexOf' of
# object DefaultsView ... is not a function", "Property 'takeKeys' of
# object InstallView ... is not a function"); a Soon the page owns stops
# with it.
ok("the page puts work off with its own Soon, never Qt.callLater on itself",
   "Qt.callLater(" not in view and "Soon {" in view and "Timer" in rd("shell/components/Soon.qml"))

print(f"shell install: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
