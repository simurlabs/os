#!/usr/bin/env bash
# The Install page's AI section and the vendor lane (ADR 0366), read from
# the files:
#  - AI comes after Games, with two tabs, Terminal (coding agents) and
#    Apps (desktop apps), every AI app in one of them, each row one line
#    with its one-colour mark (ADR 0365);
#  - the tabs are the menu's look: one lit by a soft fill, no accent line,
#    no ring, no numeric radius; Left and Right step through them before
#    the next section; nothing runs when the page opens (ADR 0312);
#  - an app Arch has comes from Arch (Codex, Gemini CLI, opencode, Qwen
#    Code, Ollama, OpenCode Desktop); an app whose licence forbids passing
#    it on comes by the vendor lane: a recipe of the vendor's own https
#    URL, version and SHA-256 per arch, a LicenseRef- licence, never a
#    recipe of packaging/ and never in [simurvan-nonfree];
#  - the lane downloads and unpacks as nobody, checks the SHA-256 before
#    anything is unpacked, runs nothing from the file, and makes a pacman
#    package of it, so removal is pacman's;
#  - left out, with the reason in the ADR: DuckStation (its licence
#    forbids repackaging), Crush (FSL), and every app not yet built.
#
#   tests/install_ai_test.sh
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, sys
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
secs = cat["sections"]
apps = cat["apps"]
ai = next((s for s in secs if s["id"] == "ai"), {})
ok("AI is the last section, after Games", [s["id"] for s in secs][-2:] == ["games", "ai"])
ok("AI has two tabs: Terminal and Apps", [(t["id"], t["title"]) for t in ai.get("tabs", [])] == [("terminal", "Terminal"), ("apps", "Apps")])
ok("AI's icon is drawn by the shell (sparkles)", ai.get("icon") == "sparkles" and '"sparkles":' in rd("shell/components/Icons.js"))
aia = [a for a in apps if a["section"] == "ai"]
ok("every AI app is in one of its tabs", bool(aia) and all(a.get("tab") in ("terminal", "apps") for a in aia))
ok("no app outside AI has a tab", all(not a.get("tab") for a in apps if a["section"] != "ai"))
term = [a["title"] for a in aia if a.get("tab") == "terminal"]
wins = [a["title"] for a in aia if a.get("tab") == "apps"]
ok("Terminal: Claude Code, Codex, Gemini CLI, opencode, Qwen Code, Copilot CLI, Cursor CLI", term == ["Claude Code", "Codex", "Gemini CLI", "opencode", "Qwen Code", "Copilot CLI", "Cursor CLI"])
ok("Apps: Claude, LM Studio, Ollama, OpenCode Desktop", wins == ["Claude", "LM Studio", "Ollama", "OpenCode Desktop"])
official = {a["id"]: a["packages"] for a in aia if not a.get("vendor")}
ok("Arch's own packages where Arch has them", official == {"codex": ["openai-codex"], "gemini-cli": ["gemini-cli"], "opencode": ["opencode"], "qwen-code": ["qwen-code"], "ollama": ["ollama"], "opencode-desktop": ["opencode-desktop"]})

# The vendor lane's recipes.
vend = [a for a in apps if a.get("vendor")]
ok("the vendor lane: Claude Code, Copilot CLI, Cursor CLI, Claude, LM Studio", [a["id"] for a in vend] == ["claude-code", "copilot-cli", "cursor-cli", "claude-desktop", "lm-studio"])
def good(a):
    v = a["vendor"]
    return (v.get("licence", "").startswith("LicenseRef-")
            and v.get("page", "").startswith("https://")
            and v.get("kind") in ("binary", "tar", "deb", "appimage")
            and re.fullmatch(r"[A-Za-z0-9._+]+", v.get("version", "")) is not None
            and v.get("files") and set(v["files"]) <= {"x86_64", "aarch64"}
            and all(f["url"].startswith("https://") and re.fullmatch(r"[0-9a-f]{64}", f["sha256"]) for f in v["files"].values())
            and (v["kind"] == "deb" or v.get("bin")))
ok("each recipe: the vendor's https URL and SHA-256 per arch, a version, a LicenseRef- licence, its commands", bool(vend) and all(good(a) for a in vend))
ok("each file pinned is the vendor's own, never one of ours", all("simurlabs" not in f["url"] for a in vend for f in a["vendor"]["files"].values()))
ok("each pins the version in its URL", all(a["vendor"]["version"].replace(".", "") in re.sub(r"[.\-_]", "", f["url"]) for a in vend for f in a["vendor"]["files"].values() if a["id"] != "lm-studio") and all("0.4.32-3" in f["url"] for f in next(a for a in vend if a["id"] == "lm-studio")["vendor"]["files"].values()))
recipes = set(os.listdir(os.path.join(root, "packaging")))
ok("no vendor app is a recipe of packaging/ (we never build or host it)", not any(a["id"] in recipes or "simurvan-vendor-" + a["id"] in recipes for a in vend))
repo_conf = rd("packaging/repo.conf")
ok("no vendor app is in [simurvan-nonfree]", not any(a["id"] in repo_conf for a in vend))
ok("an AppImage that needs unsquashfs brings it first", all("squashfs-tools" in a["packages"] for a in vend if a["vendor"]["kind"] == "appimage"))
ok("a menu entry for an AppImage, from its own file", all(a["vendor"].get("desktop", {}).get("file", "").endswith(".desktop") for a in vend if a["vendor"]["kind"] == "appimage"))

# The lane itself (crates/simurvan-cli/src/vendor.rs).
lane = rd("crates/simurvan-cli/src/vendor.rs")
apps_rs = rd("crates/simurvan-cli/src/apps.rs")
ok("download and unpacking run as a user ID of their own (not nobody), never gaining a privilege", '"setpriv"' in lane and '"--no-new-privs"' in lane and "PRIVATE_IDS" in lane and '"nobody"' not in lane)
ok("https only, redirects too", '"--proto",\n            "=https",\n            "--proto-redir",\n            "=https",' in lane)
ok("the SHA-256 is checked before anything is unpacked", 0 < lane.find("if got != file.sha256") < lane.find("match v.kind {"))
ok("the file checked is a copy of root's, never read through a link", 0 < lane.find("copy_plain(&fetched, &dl)") < lane.find("let got = sha256_of(&dl)") and "O_NOFOLLOW" in lane)
ok("a machine that wants signed local packages is told before the download", 0 < lane.find('"pacman-conf", &["LocalFileSigLevel"]') < lane.find('"curl"'))
ok("the download is bounded by the pinned size and reads no curlrc", '"-q",' in lane and '"--max-filesize"' in lane)
ok("the package keeps no extended attributes (no file capabilities)", '"--no-xattrs"' in lane and '"--no-acls"' in lane)
ok("nothing from the file runs: an AppImage is read with unsquashfs at its offset", '"unsquashfs"' in lane and '"-offset"' in lane and "appimage_offset" in lane and "--appimage-extract" not in lane)
ok("a .deb's scripts never run and its files stay in a desktop app's places", "DEB_ALLOWED" in lane and "postinst" not in lane.replace("maintainer scripts", ""))
ok("set-user-ID bits come off; modes are a system package's whatever the umask", "fn shared_mode" in lane and "(u << 6) | (go << 3) | go" in lane and "dirs_0755(&m.root, WORK)" in lane)
ok("a pacman package owns the files; pacman -U under the update lock", '"pacman", &["-U", "--noconfirm"' in lane and "lock_for_change" in apps_rs and "vendor::install_on" in apps_rs)
ok("the package's files are root's", '"--uid".to_owned(),\n        "0".to_owned()' in lane)
ok("removal takes the made package with the app's own", "fn owned(&self)" in apps_rs and "vendor::package_name(&self.id)" in apps_rs)

# The page.
view = rd("shell/launcher/install/InstallView.qml")
strip = view[view.find("id: tabStrip"):view.find("ListView {", view.find("id: tabStrip"))]
ok("the tab strip is over the list, shown for a section with tabs", "visible: root.tabs.length > 0 && !root.searching" in strip)
ok("a lit tab is a soft fill only: no accent, no border, no line", "Theme.cursorFill" in strip and "Theme.accent" not in strip and "border" not in strip and "height: 1\n" not in strip)
ok("no numeric radius in the strip", re.search(r"radius:\s*\d", strip) is None)
ok("while searching, Left and Right step sections, never the hidden tabs", "if (!root.searching && root.tabs.length > 0 && t >= 0 && t < root.tabs.length)" in view)
ok("Left and Right step through the tabs before the next section", "root.tab = root.tabs[t].id" in view and "root.tabs[root.tabs.length - 1].id" in view)
ok("a section's rows are its open tab's", 'a.tab === root.currentTab' in view)
ok("each tab can be read and pressed by assistive technology", "Accessible.role: Accessible.PageTab" in strip and "Accessible.onPressAction" in strip)
ok("the rail has room for its eleven rows", "Layout.preferredHeight: 406" in view)

# Marks: CC0 only, or ours.
icons = {a["id"]: a["icon"] for a in aia}
ok("marks from Simple Icons (CC0) where the logo carries no licence of its own", all(icons[i] == f"mark:{m}" for i, m in [("claude-code", "claudecode"), ("gemini-cli", "googlegemini"), ("opencode", "opencode"), ("qwen-code", "qwen"), ("cursor-cli", "cursor"), ("claude-desktop", "claude"), ("lm-studio", "lmstudio"), ("ollama", "ollama")]))
ok("Codex takes a glyph drawn here (OpenAI's mark is not in 16.42.0); Copilot CLI its own mark, MIT (ADR 0373)", icons.get("codex") == "glyph:prompt" and icons.get("copilot-cli") == "mark:githubcopilot")

# Left out, and said why.
adr = rd("docs/adr/0366-ai-in-install-and-the-vendor-lane.md")
ok("ADR 0366 is there and in the index", bool(adr) and "0366" in rd("docs/adr/README.md"))
ok("DuckStation and Crush are left out, and the ADR says why", not any(a["id"] in ("duckstation", "crush") for a in apps) and "DuckStation" in adr and "PolyForm" in adr and "Crush" in adr)
ok("the changelog says it", "ADR 0366" in rd("CHANGELOG.md").split("## [", 2)[1])
ok("docs/CLI.md says what `simurvan apps add` does for a vendor app", "vendor" in rd("docs/CLI.md"))

print(f"{passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
