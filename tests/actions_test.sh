#!/usr/bin/env bash
# One list of every action (ADR 0196): system/usr/share/simurvan/actions.json.
# Read from the files themselves:
#  - every action has its own id, and no chord is bound twice (nor over a
#    key keys.lua binds in a loop);
#  - every action is reached from the keyboard: a key, or the Simurvan menu
#    (SUPER+Space, then the arrows);
#  - every action says what it does in a way that exists: a shell call the
#    shell answers, an app the apps layer names, a window action keys.lua
#    knows, or a command;
#  - every menu entry is one the menu knows how to open, in a group that
#    exists, with an icon that exists;
#  - the menu, the Keys panel and the key chips read this list, keys.lua
#    binds from it, and nothing binds an action's key outside it;
#  - SUPER+ALT stays the person's own; nothing a person reads says MOD;
#  - Hyprland's reader (hypr/json.lua) reads the file exactly as Python does.
set -uo pipefail
ROOT=${ACTIONS_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}

python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, shutil, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
passed, fails = [0], []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

try:
    doc = json.loads(rd("system/usr/share/simurvan/actions.json"))
except ValueError:
    doc = {}
acts = doc.get("actions", [])
groups = {g["id"] for g in doc.get("groups", [])}
kgroups = {g["id"] for g in doc.get("key_groups", [])}
ok("actions.json lists the actions", len(acts) >= 40)

ids = [a["id"] for a in acts]
dup = sorted({i for i in ids if ids.count(i) > 1})
ok("every action has its own id (" + ", ".join(dup) + ")", acts and not dup)

def norm(c):
    return c.replace(" ", "").upper()
binds = [norm(a["bind"]) for a in acts if "bind" in a]
dupb = sorted({b for b in binds if binds.count(b) > 1})
ok("no chord is bound twice (" + ", ".join(dupb) + ")", binds and not dupb)
loop = {norm(k) for k in ["H", "J", "K", "L", "left", "down", "up", "right"]}
loop |= {"SHIFT+" + k for k in loop} | {str(i) for i in range(1, 10)} | {"SHIFT+" + str(i) for i in range(1, 10)}
loop |= {"MOUSE:272", "MOUSE:273"}
over = sorted(set(binds) & loop)
ok("no action takes a key keys.lua binds in a loop (" + ", ".join(over) + ")", acts and not over)
ok("SUPER+ALT is never bound", acts and not any(b.startswith("ALT") or "+ALT" in b for b in binds))

def shown(a):
    return " + ".join({"Esc": "Escape", ",": "comma", "/": "slash", ".": "period", "[": "bracketleft", "]": "bracketright"}.get(k, k) for k in a["key"][1:])
mism = [a["id"] for a in acts if "bind" in a and ("key" not in a or a["key"][0] != "SUPER" or shown(a) != a["bind"])]
ok("every key shown is the chord bound, with SUPER (" + ", ".join(mism) + ")", acts and not mism)

unreach = [a["id"] for a in acts if not (a.get("bind") or a.get("group") or a.get("family"))]
ok("every action is reached from the keyboard (" + ", ".join(unreach) + ")", acts and not unreach)
nokey = [a["id"] for a in acts if "key" in a and a.get("keys") not in kgroups]
ok("every key is on the Keys panel, in a group it has (" + ", ".join(nokey) + ")", acts and not nokey)
# ADR 0229: the keys the Keys panel opens on are actions with keys, each once.
top = doc.get("top_keys", [])
byid = {a["id"]: a for a in acts}
badtop = [i for i in top if i not in byid or "key" not in byid[i] or top.count(i) > 1]
ok("the Keys panel opens on 4 to 8 keys that exist (" + ", ".join(badtop) + ")", 4 <= len(top) <= 8 and not badtop)
ok("the menu, the terminal and the Keys panel are among them", {"shell:launcher", "app:terminal", "panel:keys"} <= set(top))
nogroup = [a["id"] for a in acts if a.get("group") and a["group"] not in groups]
ok("every menu entry is in a group that exists (" + ", ".join(nogroup) + ")", acts and not nogroup)

shell = rd("shell/shell.qml")
ipc = set(re.findall(r'function ([a-z]+)\(', shell[shell.find("IpcHandler"):]))
apps = set(re.findall(r'^\s+([a-z]+) = "', rd("system/usr/share/simurvan/hypr/apps.lua"), re.M))
lua = rd("system/usr/share/simurvan/hypr/keys.lua")
# ADR 0370: the layout keys are the Lua module's (hypr/layouts.lua).
hlact = set(re.findall(r'^\s+([a-z]+) = function\(\) return (?:hl|simurvan\.layout)\.', lua, re.M))
bad = []
for a in acts:
    d = a.get("do")
    if d is None:
        if "bind" in a:
            bad.append(a["id"])
        continue
    kind, _, arg = d.partition(":")
    good = (kind == "shell" and arg.split(" ")[0] in ipc) or (kind in ("app", "open", "here", "show") and arg in apps) \
        or (kind == "hl" and arg in hlact) or (kind == "exec" and arg != "")
    if a.get("fallback") and a["fallback"] not in apps:
        good = False
    if not good:
        bad.append(a["id"])
ok("every action does something that exists (" + ", ".join(bad) + ")", acts and not bad)
# ADR 0219: the terminal starts in the folder of the window in front, and
# Files opens on it; keys.lua runs both through `simurvan here`.
ok("the terminal key starts in the folder in front", any(a.get("do") == "here:terminal" and a.get("bind") == "Return" for a in acts))
ok("the Files key opens on the folder in front", any(a.get("do") == "show:files" and a.get("bind") == "E" for a in acts))
ok("keys.lua starts here: and show: through simurvan here",
   'return app("simurvan here -- " .. cmd)' in lua and 'return app("simurvan here --show -- " .. cmd)' in lua
   and 'kind == "here" then return here(apps[arg])' in lua and 'kind == "show" then return show(apps[arg])' in lua
   and '["do"] = "here:terminal"' in lua)

menu = rd("shell/services/Menu.qml")
known_shell = set(re.findall(r'kind === "shell" && name === "([a-z]+)"', menu))
known = {"panel", "menu", "toggle", "tool", "power", "sys"}
cant = [a["id"] for a in acts if a.get("group") and not (a["id"].split(":")[0] in known or (a["id"].startswith("shell:") and a["id"][6:] in known_shell))]
ok("the menu opens every entry it shows (" + ", ".join(cant) + ")", acts and not cant)
# ADR 0218: a sys: entry is a `simurvan system` subcommand, run by the
# System service; a `when` names a test the menu knows.
main_rs = rd("crates/simurvan-cli/src/main.rs")
enum = main_rs[main_rs.find("enum SystemCmd"):]
enum = enum[:enum.find("\n}")]
subs = {re.sub(r"(?<!^)([A-Z])", r"-\1", v).lower() for v in re.findall(r"^\s+([A-Z][A-Za-z]+)\b", enum, re.M)}
sysrun = rd("shell/services/System.qml")
nosub = [a["id"] for a in acts if a["id"].startswith("sys:") and not (a["id"][4:] in subs and '"' + a["id"][4:] + '"' in sysrun)]
ok("every sys: entry is a simurvan system subcommand the shell runs (" + ", ".join(nosub) + ")", acts and subs and not nosub)
badwhen = [a["id"] for a in acts if "when" in a and not (a["when"] in ("hibernate", "firmware", "fingerprint") and 'when === "' + a["when"] + '"' in sysrun)]
ok("every when is one the menu tests (" + ", ".join(badwhen) + ")", acts and not badwhen)
ok("the menu leaves out what the machine cannot do", "System.can(a.when)" in menu)
icons = set(re.findall(r'^\s+"([a-z0-9-]+)": "', rd("shell/components/Icons.js"), re.M))
noicon = [a["id"] for a in acts if a.get("group") and a.get("icon") not in icons]
noicon += [g["id"] for g in doc.get("groups", []) if g.get("icon") not in icons]
ok("every menu entry and group has an icon that exists (" + ", ".join(noicon) + ")", acts and not noicon)
eng = [a["id"] for a in acts if not re.fullmatch(r"[A-Za-z0-9 ,.\-/&'()]+", a["title"])]
ok("every title is English (" + ", ".join(eng) + ")", acts and not eng)
ok("nothing says MOD", not re.search(r"\bMOD\b", json.dumps(doc)))

# The readers.
ok("the menu reads its entries and groups from actions.json", "Actions.menuActions" in menu and "Actions.groups" in menu and '["panel:wifi"' not in menu)
sc = rd("shell/services/Shortcuts.qml")
ok("the key chips and the Keys panel read actions.json", "Actions.panelKeys" in sc and "Actions.keySheet" in sc and '"SUPER"' not in sc)
ok("the shell reads the installed file, else the checkout's", '"/usr/share/simurvan/actions.json"' in rd("shell/services/Actions.qml") and "blockLoading: true" in rd("shell/services/Actions.qml"))
la = rd("shell/launcher/Launcher.qml")
ok("the menu shows the selected row's own key", "Actions.byId(row.modelData.id)" in la and "visible: row.sel && action !== null" in la)
ok("keys.lua binds every action from actions.json", 'read(root .. "/usr/share/simurvan/actions.json")' in lua and "hl.bind(key(a.bind), d" in lua)
literal = re.findall(r'hl\.bind\(key\("([^"]+)"\)', lua)
ok("keys.lua binds no single action outside the list (" + ", ".join(literal) + ")", set(literal) <= {"mouse:272", "mouse:273"})
ok("keys.lua hands the Keys panel each bound key's own dispatcher, by id (ADR 0229)",
   "simurvan.action = function(id) return bound[id] end" in lua and "if a.id then bound[a.id] = d end" in lua
   and lua.index("bound[a.id] = d") < lua.index("hl.bind(key(a.bind), d"))
np = byid.get("panel:project", {})
ok("New project (ADR 0230) stays SUPER+Ctrl+N in Projects, opens its panel, and is found by folder, git or repo",
   np.get("key") == ["SUPER", "CTRL", "N"] and np.get("group") == "projects" and np.get("do") == "shell:toggle project"
   and all(w in np.get("words", "").split() for w in ("folder", "git", "repo")))
ok("keys.lua keeps the core keys when the list cannot be read", 'bind = "Return"' in lua and 'bind = "Space"' in lua and 'bind = "Q"' in lua)

# Hyprland's own reader agrees with Python, byte for byte on every field.
luabin = shutil.which("lua5.4") or shutil.which("lua")
if luabin:
    prog = r'''
local j = dofile(arg[1]).read(arg[2])
local function dump(v)
  if type(v) == "table" then
    if #v > 0 or next(v) == nil then
      local o = {} for _, x in ipairs(v) do o[#o+1] = dump(x) end return "[" .. table.concat(o, ",") .. "]"
    end
    local ks = {} for k in pairs(v) do ks[#ks+1] = k end table.sort(ks)
    local o = {} for _, k in ipairs(ks) do o[#o+1] = string.format("%q", k) .. ":" .. dump(v[k]) end
    return "{" .. table.concat(o, ",") .. "}"
  end
  if type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
io.write(dump(j))
'''
    r = subprocess.run([luabin, "-", os.path.join(root, "system/usr/share/simurvan/hypr/json.lua"),
                        os.path.join(root, "system/usr/share/simurvan/actions.json")],
                       input=prog, capture_output=True, text=True)
    def pdump(v):
        if isinstance(v, list):
            return "[" + ",".join(pdump(x) for x in v) + "]"
        if isinstance(v, dict):
            if not v:
                return "[]"
            return "{" + ",".join(lq(k) + ":" + pdump(v[k]) for k in sorted(v)) + "}"
        if isinstance(v, bool):
            return "true" if v else "false"
        if isinstance(v, str):
            return lq(v)
        return str(v)
    def lq(s):
        return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'
    ok("hypr/json.lua reads actions.json as Python does", r.returncode == 0 and doc and r.stdout == pdump(doc))
    bad_json = subprocess.run([luabin, "-", os.path.join(root, "system/usr/share/simurvan/hypr/json.lua")],
                              input='local ok = pcall(dofile(arg[1]).decode, "{\\"a\\": [1, 2,}") io.write(ok and "accepted" or "refused")',
                              capture_output=True, text=True)
    ok("hypr/json.lua refuses broken JSON, never guesses", bad_json.stdout == "refused")
else:
    print("skip: no lua interpreter")

print(f"actions: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
