#!/usr/bin/env bash
# The Updates panel (ADR 0210), read from the files.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, sys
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

up = rd("shell/panels/updates/UpdatesPage.qml")
sv = rd("shell/services/Updates.qml")
logic = rd("shell/services/UpdateLogic.js")
ui = rd("shell/services/Ui.qml")
cli = rd("crates/simurvan-cli/src/main.rs") + rd("crates/simurvan-cli/src/sys_cmds.rs")
doc = rd("docs/CLI.md")
keys = rd("docs/KEYBINDINGS.md")
try:
    acts = json.loads(rd("system/usr/share/simurvan/actions.json"))["actions"]
except (ValueError, KeyError):
    acts = []

ok("Updates page and service exist", up != "" and sv != "")
ok("Updates is a panel the shell opens", '"updates"' in ui)
ok("SUPER+CTRL+G opens it, from the menu too", any(a.get("id") == "panel:updates" and a.get("bind") == "CTRL + G" and a.get("do") == "shell:toggle updates" for a in acts) and "`SUPER+CTRL+G` | `panel.updates`" in keys)
ok("the list is read without root, as JSON", '["simurvan", "update", "--dry-run", "--json"]' in sv and "fn pending_json" in cli)
ok("updating, listing and rolling back go through the polkit agent", sv.count('"pkexec", "simurvan"') == 3 and "sudo" not in sv)
ok("nothing opens a terminal", "terminal" not in up + sv and "foot" not in sv)
ok("the earlier systems are read as JSON", '"rollback", "--list", "--json"' in sv and "fn snapshots_json" in cli)
ok("the CLI documents both --json flags", "--dry-run --json" in doc and "--list --json" in doc)
ok("opens with one large summary line", "id: summary" in up and "24 * Appearance.textScale" in up)
ok("the summary says up to date, how many, or restart", all(w in up for w in ['"Up to date"', '" updates"', '"Restart to finish"']))
ok("ADR 0338: the update's steps show while it runs, read from its progress lines", "SplitParser" in sv and "root.readProgress(line)" in sv and "id: progressBlock" in up)
ok("a refused password is said plainly", "126" in sv and "the password was not given" in sv)
ok("rolling back takes Enter twice within 3 s", "Enter again to roll back" in up and "interval: 3000" in up and "armed:" in up)
ok("what just happened is said on the summary", "summary.say(" in up and "interval: 1800" in up)
# changed (ADR 0367): no key-hint footer (Saman); U still updates.
ok("no keys at the foot; U still updates and Enter rolls back", "hints: root.hints" not in up and "KeyHints" not in up and "Qt.Key_U" in up and "Enter again to roll back" in up)
ok("an empty list of earlier systems says what comes there", "The system before each update shows here." in up)
ok("keeps the keyboard when rows go", "onActiveFocusItemChanged" in up and "Qt.callLater" in up and "KeyNavigation" not in up)
ok("0222: a base package the update adds is said as new, from the JSON's added",
   "Fmt.change(modelData)" in up and 'return "new";' in logic and '"added": true' in cli and 'Some(up::NEW)' in cli)
ok("0223: a package that leaves the base set is said as leaving, from the JSON's dropped",
   "Fmt.change(modelData)" in up and 'return "leaves";' in logic and '"dropped": true' in cli and 'Some(up::DROPPED)' in cli)
ok("colours are Theme tokens only", not re.search(r'"#[0-9a-fA-F]{3,8}"', up + sv))
print(f"shell updates: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
