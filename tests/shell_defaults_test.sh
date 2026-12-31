#!/usr/bin/env bash
# Default apps (ADR 0259), read from the files themselves:
#  - the menu lists Default apps under Settings (group setup), found by
#    the words people use; it opens inside the menu's card, built only
#    while open, and the Settings tab stays lit;
#  - the page reads and changes nothing itself: the list is `simurvan
#    defaults list --json`, a choice `simurvan defaults set KIND ID`, each
#    stopped after a few seconds; a kind with no app offers Install,
#    searched for the kind, whose Back comes back here;
#  - the keys (SUPER+Return, Files, browser, editor), apps that run in a
#    terminal from the menu, a project's terminal and the System panel's
#    terminal all start through `simurvan defaults`; no program name of a
#    terminal is written where they start;
#  - the look: the kit's rows (AppRow, Feel, AppMark), square outer corners,
#    no blur, no monospace, no uppercase, no animation of its own, no
#    timer that runs script; it mirrors right to left;
#  - the CLI has the four commands, each in docs/CLI.md.
set -uo pipefail
ROOT=${DEFAULTS_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}

python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
def n(t):
    return re.sub(r"\s+", " ", t)
passed, fails = [0], []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

view = rd("shell/launcher/defaults/DefaultsView.qml")
nview = n(view)
row = rd("shell/components/AppRow.qml")
svc = n(rd("shell/services/Defaults.qml"))
la = n(rd("shell/launcher/Launcher.qml"))
ui = n(rd("shell/services/Ui.qml"))
menu = n(rd("shell/services/Menu.qml"))
inst = n(rd("shell/launcher/install/InstallView.qml"))
icons = rd("shell/components/Icons.js")
main = rd("crates/simurvan-cli/src/main.rs")
mod = rd("crates/simurvan-cli/src/defaults.rs")
try:
    acts = json.loads(rd("system/usr/share/simurvan/actions.json")).get("actions", [])
except ValueError:
    acts = []
a = next((x for x in acts if x.get("id") == "menu:defaults"), {})

# Reaching it.
ok("Settings lists Default apps", a.get("group") == "setup" and a.get("title") == "Default apps" and "do" not in a and "key" not in a)
words = set(a.get("words", "").split())
ok("it is found by the words people use", {"default", "browser", "terminal", "editor", "files", "mail", "pdf", "images", "video", "music", "archives"} <= words)
ok("its icon is a line icon of the kit", ('"' + a.get("icon", "?") + '":') in icons)
ok("it opens inside the card, built only while open", 'active: Ui.menuPage === "defaults" && win.onThisScreen' in la and "sourceComponent: DefaultsView {" in la)
ok("the keys go to it like the other pages", 'Ui.menuPage === "defaults" ? defaultsView.item' in la)
ok("the Settings tab stays lit while it is open (ADR 0342: a picker lights none)", 'readonly property string pageTab: MenuText.pickers.indexOf(Ui.menuPage) >= 0 ? "" : Ui.menuPage.startsWith("install") ? "install" : Ui.menuPage === "" ? "" : "settings"' in la)

# The work is the CLI's.
ok("the list is `simurvan defaults list --json`", '["simurvan", "defaults", "list", "--json"]' in svc)
ok("a choice is `simurvan defaults set KIND ID`", '["simurvan", "defaults", "set", kind, id]' in svc)
ok("a choice shows at once, then the list is read again", "root.rows = root.rows.map(" in svc and re.search(r"onExited: code => \{.*root\.load\(\);", svc) is not None)
ok("each call is stopped after a few seconds", "interval: 5000" in svc and "lister.running = false" in svc and "setter.running = false" in svc)
ok("the page runs nothing itself", "Process" not in view and "execDetached" not in view and "Quickshell.exec" not in view)
ok("no app or kind is written in QML", not re.search(r'(chromium|firefox|nautilus|foot|kitty|alacritty)', view + rd("shell/services/Defaults.qml"), re.I))

# A kind with nothing: Install, searched for it, and back.
ok("a kind with no app says so", "No app installed opens" in view and '"None installed"' in view)
ok("it offers Install searched for the kind", "onActivated: root.install(kindBox.r.install)" in nview
   and "Ui.installWords = words; Ui.installBack = \"defaults\"; Ui.menuPage = \"install\";" in la)
ok("the Install page searches the words it is given as it opens", "function takeWords() { if (!Ui.installWords) return; field.text = Ui.installWords; Ui.installWords = \"\"; }" in inst and "root.takeWords(); }" in inst)
ok("its Back comes back to Default apps", 'if (Ui.installBack !== "") { Ui.menuPage = Ui.installBack; Ui.installBack = ""; } else win.closePage();' in la)
ok("leaving the menu forgets both", 'installWords = ""; installBack = "";' in ui)

# Keys.
ok("Up/Down (J, K) walk; Esc closes the menu, Backspace closes the drawer then goes back (ADR 0342)",
   "Key_Escape) { Ui.launcherOpen = false; }" in nview
   and re.search(r"Key_Backspace\) \{ if \(root\.drawer !== \"\"\) \{ root\.drawer = \"\";.*?\} else root\.back\(\);", nview) is not None
   and "k === Qt.Key_Down || k === Qt.Key_J" in view and "k === Qt.Key_Up || k === Qt.Key_K" in view)
ok("Enter or Space on a row runs it", "event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space" in row)
ok("a drawer opens on the app in use", "if (c && c.current) return c;" in nview and "r.firstChoice().forceActiveFocus()" in nview)
ok("the keys come back to the kind after a choice", "function choose(kind, id) { Defaults.set(kind, id); root.drawer = \"\"; root.at = kind; soon.call(root.refind);" in nview)
ok("its keys are listed with the menu's", "Default apps: a kind's apps, then use one" in rd("shell/services/MenuText.js") and "Default apps: a kind's apps, then use one" in rd("docs/KEYBINDINGS.md"))

# The look.
both = view + row
ok("rows of the kit: AppRow with Feel and AppMark", "AppRow {" in view and "Feel {" in row and "AppMark {" in row)
ok("no animation of its own and no timer that runs script on its own",
   re.search(r"\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation|Behavior|FrameAnimation|AnimationController)\b", both) is None
   and "Timer {" not in view)
ok("no blur, no monospace, no uppercase", re.search(r"MultiEffect|FastBlur|GaussianBlur|blurEnabled|[Mm]ono|font\.capitalization|toUpperCase", both) is None)
ok("square outer corners: no radius of its own", re.search(r"\bradius:", both) is None)
ok("the drawer and the chevron follow the reading direction", "LayoutMirroring.enabled ? 180 : 0" in row)
ok("figures are the theme's tabular ones (Label)", "Label {" in row and "Text {" not in row)

# Everything that starts a terminal or a default app goes through it.
lua = rd("system/usr/share/simurvan/hypr/apps.lua")
ok("the keys open the apps chosen", all(f'{k} = "simurvan defaults open {k}"' in lua for k in ("terminal", "files", "browser", "editor")))
ok("every app starts through simurvan defaults launch (terminal apps in the one chosen, ADR 0393 scope)", 'if (kind === "app") Quickshell.execDetached(["simurvan", "defaults", "launch", it.entry.id]);' in menu and "entry.execute()" not in menu)
ok("a project's terminal is the one chosen", '"simurvan defaults open terminal --dir " + Hypr.sh(p.path)' in rd("shell/services/Projects.qml"))
ok("the System panel's terminal is the one chosen", 'const IN_TERMINAL: [&str; 3] = ["defaults", "open", "terminal"];' in rd("crates/simurvan-cli/src/system_panel.rs"))
ok("no terminal is named where one starts", re.search(r'"foot\b', rd("shell/services/Projects.qml") + rd("crates/simurvan-cli/src/system_panel.rs").split("#[cfg(test)]")[0]) is None)

# The CLI.
cli = rd("docs/CLI.md")
ok("the CLI has list, set, open and launch", all(x in main for x in ("DefaultsCmd::List", "DefaultsCmd::Set", "DefaultsCmd::Open", "DefaultsCmd::Launch")))
ok("docs/CLI.md has a row for each", all(x in cli for x in ("`simurvan defaults list [--json]`", "`simurvan defaults set KIND APP`", "`simurvan defaults open KIND [--dir DIR] [--title T] [ARG...]`", "`simurvan defaults launch APP [ARG...]`")))
ok("the files written are the freedesktop ones", '"mimeapps.list"' in mod and '"xdg-terminals.list"' in mod and "flatpak/exports/share" in mod)
# ADR 0380: one atomic write for every panel, main.rs's (synced, links kept).
ok("a write is one rename", "write_text(" in mod and "fn write_atomic(" not in mod and "pub(crate) fn write_text(" in main and "std::fs::rename(&tmp, path)" in main and "sync_all" in main)
ok("every kind's icon is in the kit", all(('"' + i + '":') in icons for i in re.findall(r'icon: "([a-z-]+)"', mod)))

# ADR 0367: work put off to after this frame dies with the page. Qt.callLater
# ran it on a page already gone (CI: "TypeError: Property 'indexOf' of
# object DefaultsView ... is not a function", "Property 'takeKeys' of
# object InstallView ... is not a function"); a Soon the page owns stops
# with it.
ok("the page puts work off with its own Soon, never Qt.callLater on itself",
   "Qt.callLater(" not in view and "Soon {" in view and "Timer" in rd("shell/components/Soon.qml"))

print(f"shell defaults: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
