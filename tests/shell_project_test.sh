#!/usr/bin/env bash
# The New project panel, made fast (ADR 0230), read from the files; the
# pure part, shell/services/ProjectLogic.js, run with node: the folder
# said first with what the machine says of it, the git folders as rows
# picked by 1 to 9, words and paths typed, Tab, the name and its clash,
# what Enter does, and errors in plain words.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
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

pp = rd("shell/panels/project/ProjectPage.qml")
pl = rd("shell/services/ProjectLogic.js")
ps = rd("shell/services/Projects.qml")
main = rd("crates/simurvan-cli/src/main.rs")
panel = rd("crates/simurvan-cli/src/project_panel.rs")

JS = r"""
const fs = require("fs"), vm = require("vm");
const out = {};
let src = "";
try { src = fs.readFileSync(process.argv[1], "utf8"); } catch (e) { console.log("{}"); process.exit(0); }
const c = {};
vm.createContext(c);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), c);
const t = (k, f) => { try { out[k] = f(); } catch (e) { out[k] = "error: " + e.message; } };
const H = "/home/saman";
const F = [
  { path: H + "/code/ketab", folder: true, git: true, branch: "dev", changed: 1000, project: null },
  { path: H + "/code/simurvan", folder: true, git: true, branch: "main", changed: 900, project: "simurvan" },
  { path: H + "/code/web", folder: true, git: true, branch: "main", changed: 800, project: null },
  { path: H + "/notes", folder: true, git: true, branch: null, changed: null, project: null },
];
const P = [{ name: "simurvan", path: H + "/code/simurvan" }, { name: "web", path: H + "/archive/web" }];
t("slug", () => [c.slug("/x/My App"), c.slug("/x/web/"), c.slug("/x/--a__b--"), c.slug("/x/" + "a".repeat(31) + "-b"), c.slug("/x/پروژه")]);
t("valid", () => [c.validName("web"), c.validName("-web"), c.validName("web-"), c.validName("Web"), c.validName(""), c.validName("a".repeat(33))]);
t("full", () => [c.full("~", H), c.full("~/code", H), c.full(" /etc ", H), c.full("code", H)]);
t("shown", () => [c.shown(H, H), c.shown(H + "/code", H), c.shown("/srv", H), c.shown(H + "x", H)]);
t("isPath", () => [c.isPath("/x"), c.isPath("~"), c.isPath("~/c"), c.isPath("web"), c.isPath("~web"), c.isPath("")]);
t("rowsAll", () => c.rows(F, "", H).length);
t("rowsWords", () => [c.rows(F, "WEB", H).map(f => c.base(f.path)), c.rows(F, "code main", H).map(f => c.base(f.path)), c.rows(F, "simurvan", H).length, c.rows(F, "zzz", H).length]);
t("rowsPath", () => [c.rows(F, "~/code/", H).length, c.rows(F, "~/nx", H).length, c.rows(F, H + "/notes", H).length]);
t("digit", () => [c.digitPick(1, "", 4), c.digitPick(4, "", 4), c.digitPick(5, "", 4), c.digitPick(1, "a", 4), c.digitPick(0, "", 4)]);
t("targetRow", () => [c.target("", H, F, 0, null).path, c.target("", H, F, 2, null).path, c.target("", H, F, 9, null).path, c.target("", H, [], 0, null)]);
t("targetPath", () => {
  const ab = { path: H + "/photos/", folder: true, git: false, branch: null, changed: null, project: null, next: [] };
  return [c.target("~/photos/", H, F, 0, ab), c.target("~/elsewhere", H, F, 0, ab)];
});
t("ago", () => [c.ago(null, 100), c.ago(100, 130), c.ago(0, 60), c.ago(0, 7200), c.ago(0, 3600), c.ago(0, 90000), c.ago(0, 5 * 86400), c.ago(0, 70 * 86400), c.ago(0, 800 * 86400)]);
t("chips", () => [c.chips(F[0], 1000 + 7200), c.chips(F[1], 900), c.chips(F[3], 0),
                  c.chips({ path: "/x", folder: true, git: false, branch: null, changed: null, project: null }, 0),
                  c.chips({ path: "/x", folder: false, git: false }, 0), c.chips({ path: "/x", folder: null }, 0), c.chips(null, 0)]);
t("clash", () => [c.nameProblem("web", H + "/code/web", P, H), c.nameProblem("web", H + "/archive/web/", P, H), c.nameProblem("ketab", H + "/code/ketab", P, H),
                  c.nameProblem("", "/x", P, H), c.nameProblem("Web Site", "/x", P, H)]);
t("enter", () => [c.enter(F[0], "ketab", P, H), c.enter(F[1], "x", P, H), c.enter(F[2], "web", P, H),
                  c.enter({ path: "/x", folder: false }, "x", P, H), c.enter({ path: "/x", folder: null }, "x", P, H), c.enter(null, "x", P, H), c.enter(F[0], " site ", P, H)]);
t("action", () => [c.action(F[0], "ketab"), c.action(F[1], "x"), c.action(F[0], "")]);
t("complete", () => [c.complete("~/co", [H + "/code/", H + "/codex/"], H), c.complete("~/cod", [H + "/code/"], H), c.complete("/srv/w", ["/srv/www/"], H),
                     c.complete("~/code", [H + "/code/", H + "/codex/"], H), c.complete("web", [H + "/web/"], H), c.complete("~/x", [], H)]);
t("errors", () => [c.plainError("error: /home/saman/x is not a folder\n", "x", H + "/x", H), c.plainError("error: project[2].name: project `web` is defined twice", "web", "/w", H),
                   c.plainError("error: could not write /home/saman/.config/simurvan/system.toml: Permission denied (os error 13)", "x", "/x", H),
                   c.plainError("", "x", "/x", H), c.plainError("error: /home/saman/.config/simurvan/system.toml: bad key", "x", "/x", H)]);
t("hints", () => [c.hints("", 4, "add").map(h => h[0][0]), c.hints("~/c", 4, "add").map(h => h[0][0]), c.hints("web", 1, "open").map(h => h[1]), c.hints("~/x", 0, "").map(h => h[1])]);
console.log(JSON.stringify(out));
"""
try:
    r = subprocess.run(["node", "-e", JS, os.path.join(root, "shell/services/ProjectLogic.js")], capture_output=True, text=True, timeout=30)
    J = json.loads(r.stdout.strip() or "{}")
except (OSError, ValueError, subprocess.TimeoutExpired):
    J = {}
g = J.get
H = "/home/saman"

ok("ProjectLogic.js holds the pure part", pl != "" and ".pragma library" in pl and 'import "../../services/ProjectLogic.js" as ProjectLogic' in pp)

# 1. Answer first: the folder, large, with what the machine says of it.
ok("the folder is said large, home as ~", "font.pixelSize: Math.round(26 * Appearance.textScale)" in pp and "ProjectLogic.shown(root.tgt.path, root.home)" in pp
   and g("shown") == ["~", "~/code", "/srv", H + "x"])
ok("its chips: branch and when git last saw a change, or a plain folder, or none there",
   g("chips") == [[{"icon": "git-branch", "text": "dev", "tone": ""}, {"icon": "clock", "text": "changed 2 hours ago", "tone": ""}],
                  [{"icon": "git-branch", "text": "main", "tone": ""}, {"icon": "clock", "text": "changed just now", "tone": ""}, {"icon": "check", "text": "Already a project", "tone": "ok"}],
                  [{"icon": "git-branch", "text": "No branch yet", "tone": ""}],
                  [{"icon": "folder", "text": "Folder, no git", "tone": ""}],
                  [{"icon": "x", "text": "No such folder", "tone": "bad"}], [], []])
ok("when, in words", g("ago") == ["", "changed just now", "changed 1 minute ago", "changed 2 hours ago", "changed 1 hour ago", "changed yesterday",
                                  "changed 5 days ago", "changed 2 months ago", "changed 2 years ago"])
ok("the headline's button says what Enter does", g("action") == ["Add ketab", "Open simurvan", "Add project"] and "ProjectLogic.action(root.tgt, nameField.text)" in pp)
ok("the chips are line icons of 22 px, stroke 2", "model: ProjectLogic.chips(root.tgt, root.now)" in pp and "size: 22; weight: 2" in pp)

# 2. The git folders as rows: 1 to 9, words, paths, Tab.
ok("the rows are `simurvan project suggest`, read once as the panel opens", '["simurvan", "project", "suggest"]' in pp and "find\", root.home" not in pp
   and "running: true" in pp)
ok("nothing typed: every folder; words find by name, path or branch; a path keeps what is under it",
   g("rowsAll") == 4 and g("rowsWords") == [["web"], ["simurvan", "web"], 1, 0] and g("rowsPath") == [3, 0, 1])
ok("1 to 9 pick a row while nothing is typed, then digits are typed", g("digit") == [0, 3, -1, -1, -1]
   and "ProjectLogic.digitPick(k - Qt.Key_0, root.q, root.list.length)" in pp and "if (i < 0) return;" in pp)
ok("the row chosen is the folder, the first (newest) one at first", g("targetRow") == [H + "/code/ketab", H + "/code/web", H + "/notes", None])
ok("a typed path is that path, its facts once `project folder` said them", g("targetPath") == [
    {"path": H + "/photos", "folder": True, "git": False, "branch": None, "changed": None, "project": None},
    {"path": H + "/elsewhere", "folder": None, "git": False, "branch": None, "changed": None, "project": None}]
   and '["simurvan", "project", "folder", "--", ProjectLogic.full(root.q, root.home)]' in pp)
ok("~ is home, a path is / or ~", g("full") == [H, H + "/code", "/etc", "code"] and g("isPath") == [True, True, True, False, False, False])
ok("Tab completes a path to what its next folders share", g("complete") == ["~/code", "~/code/", "/srv/www/", None, None, None]
   and "k === Qt.Key_Tab && root.pathTyped" in pp and "ProjectLogic.complete(root.q, root.about.next, root.home)" in pp)
ok("a folder already a project is shown as such, Enter opens it", '"check" : "git-branch"' in pp and '"Project " + (row.modelData.project' in pp
   and g("enter")[1] == {"kind": "open", "name": "simurvan"} and "Projects.openProject(p)" in pp)
ok("Up and Down move through the rows", "k === Qt.Key_Down && !root.pathTyped" in pp and "root.move(1)" in pp)

# 3. The name: made from the folder, a clash said at once.
ok("a folder's name as a project name", g("slug") == ["my-app", "web", "a-b", "a" * 31, ""] and g("valid") == [True, False, False, False, False, False])
ok("a name taken by another folder is said in words before Add; its own folder is no clash",
   g("clash") == ["“web” is already the project at ~/archive/web", "", "", "Give it a name", "A name is a-z, 0-9 and -, up to 32, not starting or ending with -"]
   and "ProjectLogic.nameProblem(nameField.text, root.tgt.path, Projects.list, root.home)" in pp)
ok("the name follows the folder until it is typed", "if (!root.named) nameField.text = root.tgt ? ProjectLogic.slug(root.tgt.path)" in pp and "function onTextEdited() { root.named" in pp)

# 4. Enter adds and opens at once; errors in plain words.
ok("Enter: add, open, or nothing with the reason", g("enter") == [
    {"kind": "add", "name": "ketab", "path": H + "/code/ketab"}, {"kind": "open", "name": "simurvan"}, {"kind": "stop", "why": "name"},
    {"kind": "stop", "why": "folder"}, {"kind": "stop", "why": "wait"}, {"kind": "stop", "why": "folder"},
    {"kind": "add", "name": "site", "path": H + "/code/ketab"}])
ok("Enter in either field goes", "k === Qt.Key_Return || k === Qt.Key_Enter" in pp and "root.go();" in pp and "onAccepted: root.go()" in pp)
ok("an added project is opened on its workspace at once", '["simurvan", "project", "add", "--name=" + e.name, "--", e.path]' in pp
   and "Projects.openProject({ name: adder.name, path: adder.path })" in pp and "pending" not in ps)
ok("a project opens on p:<name>, a terminal in its folder the first time", 'return "p:" + p.name;' in ps and '"simurvan defaults open terminal --dir " + Hypr.sh(p.path)' in ps)
ok("what `project add` said, in plain words", g("errors") == [
    "~/x is not a folder", "“web” is already a project", "Could not save it: Permission denied (os error 13)",
    "The project could not be added", "Your settings have a mistake, so nothing was added: /home/saman/.config/simurvan/system.toml: bad key"]
   and "ProjectLogic.plainError(adderErr.text, adder.name, adder.path, root.home)" in pp)

# 5. Bounded and fast, in Rust, nothing polls.
ok("`simurvan project suggest` and `folder` exist", "Suggest {" in main and "Folder {" in main and "project_panel::suggest_cmd(home, file)" in main)
ok("the walk is bounded: 3 deep, 4000 folders, 400 ms, 60 kept, no git process",
   "depth: 3," in panel and "folders: 4000," in panel and "Duration::from_millis(400)" in panel and "keep: 60," in panel and "Command::new" not in panel)
ok("hidden folders, node_modules and a repository's inside are not walked", "n.starts_with('.')" in panel and '"node_modules"' in panel)
ok("nothing polls: no repeating timer, the scan runs once", "repeat: true" not in pp and pp.count("Timer {") == 1 and "interval: 120" in pp)

# The keys, as caps; the rules of the shell.
# changed (ADR 0367): no key-hint footer, as caps or as words (Saman).
ok("no keys at the foot (ADR 0367); the Enter cap on the field stays", g("hints") == [["1–4", "↑↓", "Enter", "Esc"], ["Tab", "Enter", "Esc"], ["Open", "Clear"], ["Complete", "Clear"]]
   and "ProjectLogic.hints(" not in pp and "KeyHints" not in pp and "id: goKeys" in pp)
ok("colours are Theme tokens only", not re.search(r'"#[0-9a-fA-F]{3,8}"', pp))
ok("no description lines under the fields", "Opens on its own workspace" not in pp and "note:" not in pp)
ok("no accent edge bar on rows", "border.color: on" not in pp and "width: 3" not in pp)
ok("the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0230-a-folder-becomes-a-project-in-one-key.md"))
   and "0230-a-folder-becomes-a-project-in-one-key.md" in rd("docs/adr/README.md"))
print(f"shell project: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
