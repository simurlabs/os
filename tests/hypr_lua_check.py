#!/usr/bin/env python3
"""Validate simurvan's Hyprland Lua config against Hyprland's own API.

Hyprland 0.57 reads only Lua. A wrong option name or dispatcher does not
fail loudly at build time, so this test runs the real config files under
Lua 5.4 with a mock `hl` built from the LuaLS stubs that Hyprland
generates from its source (tests/fixtures/hyprland-0.57.2-stubs.lua).

It checks: every hl.config key exists, every hl.* and hl.dsp.* function
exists, bind options and layer/monitor spec fields exist, no chord is
bound twice in one compositor's config, every event exists, and the theme file `simurvan theme
render hyprland` writes. And the cursor behind the login's cover (ADR
0074): hidden in a session greetd started until the cover's layer closes
(or 10 s), once a session.

And the layers (ADR 0028 decision 2): every section loads system, then
machine (/etc/simurvan, as `simurvan machine detect` and the installer
write it), then user (~/.config/simurvan, as setup-user writes it), in
that order; a later layer wins; a missing file is silent; a broken one is
printed and the rest still loads.

Usage: python3 tests/hypr_lua_check.py [path/to/simurvan]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STUBS = os.path.join(ROOT, "tests/fixtures/hyprland-0.57.2-stubs.lua")
SHARE = os.path.join(ROOT, "system/usr/share/simurvan")
SYSTEM = os.path.join(SHARE, "hypr/simurvan.lua")
USER_SKEL = os.path.join(SHARE, "skel/hypr/hyprland.lua")
USER_LAYER_SKEL = os.path.join(SHARE, "skel/simurvan")
# The login screen's compositor (ADR 0014): checked the same way.
GREETER = os.path.join(SHARE, "greeter/hyprland.lua")
SECTIONS = ["monitors", "env", "input", "look", "apps", "autostart", "rules", "keys"]


def parse_events(text):
    m = re.search(r"^---@alias HL\.EventName\n((?:---\|.*\n)+)", text, re.M)
    return set(re.findall(r'"([a-z_.]+)"', m.group(1))) if m else set()


def parse_stubs(text):
    keys = set(re.findall(r'^---\| "([a-z0-9_.:-]+)"', text, re.M))
    classes = {}
    current = None
    for line in text.splitlines():
        m = re.match(r"^---@class (HL\.[A-Za-z]+)", line)
        if m:
            current = m.group(1)
            classes.setdefault(current, set())
            continue
        m = re.match(r"^---@field (\[?'?[A-Za-z0-9_.]+'?\]?)\??", line)
        if m and current:
            classes[current].add(m.group(1).strip("[]'"))
            continue
        if not line.startswith("---"):
            current = None
    return keys, classes


MOCK = r"""
local spec = SPEC
local errors = {}
local function err(msg) errors[#errors + 1] = msg end
local function set(list) local s = {} for _, v in ipairs(list) do s[v] = true end return s end
local keys = set(spec.keys)
local api = set(spec.api)
local dsp = {}
for ns, names in pairs(spec.dsp) do dsp[ns] = set(names) end
local bindopts = set(spec.bindopts)
local layerspec = set(spec.layerspec)
local monitorspec = set(spec.monitorspec)
local events = set(spec.events)
local prints = {}
print = function(...)
  local t = {}
  for i = 1, select("#", ...) do t[#t + 1] = tostring(select(i, ...)) end
  prints[#prints + 1] = table.concat(t, " ")
end

local function check_fields(what, t, allowed)
  for k in pairs(t) do
    if not allowed[k] then err(what .. ": unknown field '" .. tostring(k) .. "'") end
  end
end

local values = {}
local function flatten(prefix, t)
  for k, v in pairs(t) do
    local key = prefix == "" and k or (prefix .. "." .. k)
    if type(v) == "table" and not keys[key] then
      flatten(key, v)
    elseif not keys[key] then
      err("hl.config: unknown option '" .. key .. "'")
    else
      values[key] = v
    end
  end
end
local timers = {}
local execs = {}
local execs_said = 0
-- ADR 0076: what was started, and at which stage (EXEC STAGE CMD).
local function say_execs(stage)
  for i = execs_said + 1, #execs do io.write("EXEC " .. stage .. " " .. execs[i] .. "\n") end
  execs_said = #execs
end

local function dispatcher(ns)
  local allowed = dsp[ns]
  return setmetatable({}, {
    __index = function(_, name)
      if dsp[ns .. "." .. name] then return dispatcher(ns .. "." .. name) end
      if not allowed[name] then err("unknown dispatcher hl.dsp." .. (ns == "root" and "" or ns:gsub("^root%.", "") .. ".") .. name) end
      return function(a) return { __dispatcher = name, arg = a } end
    end,
  })
end

local curves = {}
local leaves = {}
for _, l in ipairs({ "global", "windows", "layers", "fade", "border", "borderangle", "shadowangle", "glowangle",
  "workspaces", "zoomFactor", "monitorAdded", "layersIn", "layersOut", "windowsIn", "windowsOut", "windowsMove",
  "fadeIn", "fadeOut", "fadeSwitch", "fadeShadow", "fadeGlow", "fadeDim", "fadeLayers", "fadeLayersIn",
  "fadeLayersOut", "fadePopups", "fadePopupsIn", "fadePopupsOut", "fadeDpms", "workspacesIn", "workspacesOut",
  "specialWorkspace", "specialWorkspaceIn", "specialWorkspaceOut" }) do leaves[l] = true end
local wrules = {}
local chords = {}
local dispatchers = {}
-- A chord bound twice in one compositor's config. The login screen's
-- (GREETER) is another compositor: it may bind what the desktop binds
-- (the lid's switch, ADR 0160).
local bound_in = { desktop = {}, greeter = {} }
local bound = bound_in.desktop
local starts = {}
hl = setmetatable({
  config = function(t) flatten("", t) end,
  bind = function(chord, d, opts)
    if type(chord) ~= "string" or chord == "" then err("hl.bind: empty chord") end
    local norm = chord:upper():gsub("%s+", "")
    if bound[norm] then err("hl.bind: '" .. chord .. "' is bound twice") end
    bound[norm] = true
    chords[norm] = (type(d) == "table" and type(d.arg) == "string") and d.arg or true
    dispatchers[norm] = d
    if type(d) ~= "table" and type(d) ~= "function" then err("hl.bind '" .. chord .. "': not a dispatcher") end
    if opts then check_fields("hl.bind '" .. chord .. "' options", opts, bindopts) end
    return {}
  end,
  layer_rule = function(t)
    check_fields("hl.layer_rule", t, layerspec)
    for k in pairs(t.match or {}) do
      if k ~= "namespace" then err("hl.layer_rule: unknown match '" .. k .. "'") end
    end
    return {}
  end,
  -- A dialog's place (RX shell E2E, run 153731463710): what each window
  -- rule asks of a floating window, said below.
  window_rule = function(t)
    if type(t) ~= "table" or type(t.match) ~= "table" then err("hl.window_rule: needs a match") return {} end
    local m = t.match.class
    if type(m) == "string" then
      local ms = t.max_size
      local msz = (type(ms) == "table" and #ms == 2) and (tostring(ms[1]) .. "," .. tostring(ms[2])) or tostring(ms)
      wrules[#wrules + 1] = "WRULE " .. m .. " float=" .. tostring(t.float) .. " center=" .. tostring(t.center)
        .. " max_size=" .. msz
    end
    return {}
  end,
  monitor = function(t)
    check_fields("hl.monitor", t, monitorspec)
    -- ADR 0238: the mode each rule asks for, said below.
    if type(t) == "table" then io.write("MONITOR '" .. tostring(t.output) .. "' " .. tostring(t.mode) .. "\n") end
  end,
  env = function(k, v)
    if type(k) ~= "string" or type(v) ~= "string" then err("hl.env: needs two strings") end
    -- ADR 0181: what a file asked of SIMURVAN_ADOPT_FRAME, said below.
    if k == "SIMURVAN_ADOPT_FRAME" then io.write("ADOPT set '" .. v .. "'\n") end
  end,
  on = function(event, fn)
    if not events[event] then err("hl.on: unknown event " .. tostring(event)) end
    starts[#starts + 1] = { event, fn }
    return {}
  end,
  exec_cmd = function(cmd)
    if type(cmd) ~= "string" then err("hl.exec_cmd: not a string") end
    execs[#execs + 1] = cmd
  end,
  timer = function(fn, opts)
    if type(fn) ~= "function" or type(opts) ~= "table" or type(opts.timeout) ~= "number" or opts.timeout <= 0
      or (opts.type ~= "oneshot" and opts.type ~= "repeat") then
      err("hl.timer: needs a function and { timeout = ms > 0, type = \"oneshot\"|\"repeat\" }")
    end
    timers[#timers + 1] = { fn = fn, opts = opts }
    return {}
  end,
  -- ADR 0241: curves and animations checked as Hyprland 0.57.2 checks them
  -- (src/config/lua/bindings/LuaBindingsConfigRules.cpp, hlCurve and
  -- hlAnimation; leaves from src/config/shared/animation/AnimationTree.cpp;
  -- styles from CHyprAnimationManager::styleValidInConfigVar), each said
  -- below as ANIM and CURVE lines.
  curve = function(name, t)
    if type(name) ~= "string" or name == "" or type(t) ~= "table" then err("hl.curve: bad arguments") return end
    if t.type ~= "bezier" then err("hl.curve(" .. name .. "): only bezier curves are ours") return end
    local p = t.points
    if type(p) ~= "table" or #p ~= 2 then err("hl.curve(" .. name .. "): points must be two points") return end
    for i = 1, 2 do
      if type(p[i]) ~= "table" or #p[i] ~= 2 or type(p[i][1]) ~= "number" or type(p[i][2]) ~= "number"
        or p[i][1] < -1 or p[i][1] > 2 or p[i][2] < -1 or p[i][2] > 2 then
        err("hl.curve(" .. name .. "): point " .. i .. " must be two numbers in -1..2")
        return
      end
    end
    curves[name] = true
    io.write(string.format("CURVE %s %g %g %g %g\n", name, p[1][1], p[1][2], p[2][1], p[2][2]))
  end,
  animation = function(t)
    if type(t) ~= "table" or type(t.leaf) ~= "string" then err("hl.animation: needs a leaf") return end
    if not leaves[t.leaf] then err("hl.animation: no such animation leaf " .. t.leaf) return end
    if t.enabled == false then io.write("ANIM " .. t.leaf .. " off\n") return end
    if type(t.speed) ~= "number" or t.speed <= 0 or t.speed > 100 then err("hl.animation(" .. t.leaf .. "): speed must be > 0") return end
    if type(t.bezier) ~= "string" or not (curves[t.bezier] or t.bezier == "default" or t.bezier == "linear") then
      err("hl.animation(" .. t.leaf .. "): no such bezier " .. tostring(t.bezier)) return
    end
    local st = t.style
    if st ~= nil then
      local l, ok = t.leaf, false
      if l:sub(1, 6) == "window" then ok = st:sub(1, 5) == "slide" or st == "gnome" or st == "gnomed" or st:match("^popin") ~= nil
      elseif l:sub(1, 10) == "workspaces" or l:sub(1, 16) == "specialWorkspace" then ok = st:sub(1, 5) == "slide" or st == "fade"
      elseif l:sub(-5) == "angle" then ok = st == "loop" or st == "once"
      elseif l:sub(1, 6) == "layers" then ok = st == "" or st == "fade" or st:sub(1, 5) == "slide" or st:match("^popin") ~= nil
      end
      if st:find("%", 1, true) and not st:match(" %d+%%$") then ok = false end
      if not ok then err("hl.animation(" .. t.leaf .. "): unknown style " .. st) return end
    end
    io.write(string.format("ANIM %s %g %s %s\n", t.leaf, t.speed, t.bezier, st or "-"))
  end,
  dsp = dispatcher("root"),
}, {
  __index = function(_, name)
    if not api[name] then err("unknown function hl." .. name) end
    return function() return {} end
  end,
})

for _, file in ipairs(FILES) do
  bound = bound_in[file == GREETER and "greeter" or "desktop"]
  local chunk, e = loadfile(file)
  if not chunk then err(e) else
    local ok, e2 = pcall(chunk)
    if not ok then err(file .. ": " .. tostring(e2)) end
  end
  -- ADR 0135: whether Hyprland animates, as each file leaves it.
  io.write("ANIMATIONS " .. file:match("[^/]+$") .. " " .. tostring(values["animations.enabled"]) .. "\n")
end
local monitor = { name = "eDP-1", width = 1920, height = 1080, physical_width = 309, physical_height = 174, scale = 1.25 }
for _, s in ipairs(starts) do
  local ok, e = pcall(s[2], monitor)
  if not ok then err("hl.on(" .. s[1] .. "): " .. tostring(e)) end
end
-- ADR 0078: the keyboard the desktop and the login screen end with.
io.write("KB " .. tostring(values["input.kb_layout"]) .. " " .. tostring(values["input.kb_options"]) .. "\n")
say_execs("start")
-- ADR 0074: the cursor while the desktop starts behind its cover.
io.write("CURSOR loaded " .. tostring(values["cursor.invisible"]) .. "\n")
local probe = os.getenv("HANDOFF_PROBE")
if probe == "cover" then
  for _, s in ipairs(starts) do
    if s[1] == "layer.closed" then s[2]({ namespace = "simurvan-wallpaper" }) end
  end
  io.write("CURSOR other-layer-closed " .. tostring(values["cursor.invisible"]) .. "\n")
  say_execs("other-layer-closed")
  for _, s in ipairs(starts) do
    if s[1] == "layer.closed" then s[2]({ namespace = "simurvan-cover" }) end
  end
  io.write("CURSOR cover-closed " .. tostring(values["cursor.invisible"]) .. "\n")
  say_execs("cover-closed")
  for _, s in ipairs(starts) do
    if s[1] == "layer.closed" then s[2]({ namespace = "simurvan-cover" }) end
  end
  say_execs("cover-closed-again")
elseif probe == "timer" then
  for _, t in ipairs(timers) do
    io.write("TIMER " .. t.opts.type .. " " .. tostring(t.opts.timeout) .. "\n")
    t.fn()
  end
  io.write("CURSOR timer " .. tostring(values["cursor.invisible"]) .. "\n")
  say_execs("timer")
elseif probe == "reload" or probe == "reload-early" then
  -- Audit RX-UI-14: a config reload reads every file again with the same
  -- _G and hl; hyprland.start does not fire again, config.reloaded does.
  -- "reload": after the cover's limit ran out with no cover ever coming;
  -- "reload-early": before it, the earlier timers still pending.
  local earlier = {}
  for _, t in ipairs(timers) do
    if probe == "reload" then t.fn() else earlier[#earlier + 1] = t end
  end
  say_execs("before-reload")
  for k in pairs(values) do values[k] = nil end
  for k in pairs(chords) do chords[k] = nil end
  bound_in = { desktop = {}, greeter = {} }
  starts, timers = {}, {}
  for _, file in ipairs(FILES) do
    bound = bound_in[file == GREETER and "greeter" or "desktop"]
    local chunk, e = loadfile(file)
    if not chunk then err(e) else
      local ok, e2 = pcall(chunk)
      if not ok then err(file .. ": " .. tostring(e2)) end
    end
  end
  for _, s in ipairs(starts) do
    if s[1] == "config.reloaded" then s[2]() end
  end
  io.write("CURSOR reload " .. tostring(values["cursor.invisible"]) .. "\n")
  for _, t in ipairs(earlier) do t.fn() end
  for _, t in ipairs(timers) do t.fn() end
  for _, s in ipairs(starts) do
    if s[1] == "layer.closed" then s[2]({ namespace = "simurvan-cover" }) end
  end
  io.write("CURSOR after-reload " .. tostring(values["cursor.invisible"]) .. "\n")
  say_execs("reload")
end
local layers = package.loaded["/usr/share/simurvan/hypr/layers"]
if layers then
  for _, l in ipairs(layers.log) do
    io.write("LOG " .. l.section .. " " .. l.layer .. " " .. l.file .. " " .. l.state .. "\n")
  end
end
for _, p in ipairs(prints) do io.write("PRINT " .. p .. "\n") end
for _, w in ipairs(wrules) do io.write(w .. "\n") end
local b = chords[("SUPER + B"):upper():gsub("%s+", "")]
io.write("BIND SUPER+B " .. tostring(b) .. "\n")
local e = chords[("SUPER + E"):upper():gsub("%s+", "")]
io.write("BIND SUPER+E " .. tostring(e) .. "\n")
local t = chords[("SUPER + Return"):upper():gsub("%s+", "")]
io.write("BIND SUPER+Return " .. tostring(t) .. "\n")
local ed = chords[("SUPER + N"):upper():gsub("%s+", "")]
io.write("BIND SUPER+N " .. tostring(ed) .. "\n")
-- ADR 0229: the Keys panel's Enter asks for a key's own dispatcher by id.
if type(simurvan) == "table" and type(simurvan.action) == "function" then
  local same = simurvan.action("app:files") == dispatchers["SUPER+E"] and simurvan.action("window:close") == dispatchers["SUPER+Q"]
    and simurvan.action("family:focus") == nil
  io.write("ACTION by id " .. tostring(same) .. "\n")
end

local n = 0 for _ in pairs(chords) do n = n + 1 end
if #errors > 0 then
  for _, e in ipairs(errors) do io.stderr:write("error: " .. e .. "\n") end
  os.exit(1)
end
io.write("ok: " .. #FILES .. " file(s), " .. n .. " binds\n")
"""


def lua_list(items):
    return "{" + ",".join(json.dumps(i) for i in sorted(items)) + "}"


def main():
    lua = shutil.which("lua5.4") or shutil.which("lua")
    if not lua:
        print("skip: no lua interpreter", file=sys.stderr)
        return 0
    simurvan = sys.argv[1] if len(sys.argv) > 1 else shutil.which("simurvan")
    with open(STUBS, encoding="utf-8") as f:
        text = f.read()
    keys, classes = parse_stubs(text)
    events = parse_events(text)
    api = classes.get("HL.API", set())
    dsp = {
        "root": classes.get("HL.DspNamespace", set()),
        "root.window": classes.get("HL.DspWindowNamespace", set()),
        "root.workspace": classes.get("HL.DspWorkspaceNamespace", set()),
        "root.group": classes.get("HL.DspGroupNamespace", set()),
        "root.cursor": classes.get("HL.DspCursorNamespace", set()),
    }
    # Sub-namespaces are reached as hl.dsp.window etc.
    dsp_lua = "{" + ",".join(f"[{json.dumps(k)}]={lua_list(v)}" for k, v in dsp.items()) + "}"
    spec = (
        "{keys=" + lua_list(keys)
        + ",api=" + lua_list(api)
        + ",dsp=" + dsp_lua
        # `mouse` is a documented bind flag (wiki binds/flags, example
        # config) that the 0.57.2 stubs do not list.
        + ",bindopts=" + lua_list(classes.get("HL.BindOptions", set()) | {"mouse"})
        + ",layerspec=" + lua_list(classes.get("HL.LayerRuleSpec", set()))
        + ",monitorspec=" + lua_list(classes.get("HL.MonitorSpec", set()))
        + ",events=" + lua_list(events)
        + "}"
    )
    if len(keys) < 100 or not api or "monitor.added" not in events:
        print("error: stubs did not parse", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmp:
        files = [SYSTEM, GREETER]
        if simurvan:
            for name in ("night", "porcelain", "lapis", "soar", "calm", "sunrise", "lagoon", "valley", "dawn", "sunset"):
                theme = os.path.join(tmp, f"theme-{name}.lua")
                subprocess.run(
                    [simurvan, "theme", "render", "hyprland", "--theme", name, "--output", theme],
                    check=True,
                )
                files.append(theme)
            # ADR 0371: the Appearance page's block of look.lua, Glass on
            # and off (with Rounded corners on and wider gaps), as
            # `simurvan appearance set` writes it. Never against the
            # desktop it may run in: stand-ins for every tool it would
            # reach first in PATH, and no session to find.
            fakes = os.path.join(tmp, "fake-bin")
            os.makedirs(fakes)
            for tool in ("hyprctl", "makoctl", "gsettings", "qs", "quickshell", "systemctl",
                         "notify-send", "pkill", "busctl", "dbus-send"):
                with open(os.path.join(fakes, tool), "w", encoding="utf-8") as f:
                    f.write("#!/bin/sh\nexit 0\n")
                os.chmod(os.path.join(fakes, tool), 0o755)
            session = ("HYPRLAND_INSTANCE_SIGNATURE", "WAYLAND_DISPLAY", "DISPLAY",
                       "DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "SWAYSOCK")
            for glass in ("on", "off"):
                home = os.path.join(tmp, "glass-" + glass)
                os.makedirs(home)
                env = {k: v for k, v in os.environ.items() if k not in session}
                env.update(HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"),
                           XDG_DATA_HOME=os.path.join(home, ".local/share"),
                           XDG_STATE_HOME=os.path.join(home, ".local/state"),
                           XDG_RUNTIME_DIR=os.path.join(home, "run"),
                           PATH=fakes + ":" + os.environ.get("PATH", ""))
                os.makedirs(env["XDG_RUNTIME_DIR"], mode=0o700)
                subprocess.run([simurvan, "appearance", "set", "--glass", glass, "--rounded", "on", "--gaps", "12"],
                               env=env, capture_output=True)
                look = os.path.join(home, ".config/simurvan/look.lua")
                block = open(look, encoding="utf-8").read() if os.path.exists(look) else ""
                if "-- simurvan: Appearance" not in block or (("blur = { enabled = true" in block) != (glass == "on")):
                    print("error: appearance set --glass " + glass + " wrote the wrong block", file=sys.stderr)
                    return 1
                files.append(look)
        else:
            print("note: no simurvan binary; theme file not checked", file=sys.stderr)
        root = os.path.join(tmp, "root")
        machine = make_machine_layer(tmp, root, simurvan)
        mock = "local FILES = " + "{" + ",".join(json.dumps(f) for f in files) + "}\n"
        mock += "local GREETER = " + json.dumps(GREETER) + "\n"
        mock += MOCK.replace("SPEC", spec, 1)
        path = os.path.join(tmp, "check.lua")
        with open(path, "w", encoding="utf-8") as f:
            f.write(mock)

        def run(home, extra=None):
            env = {"PATH": os.environ.get("PATH", ""), "HOME": home, "SIMURVAN_ROOT": root,
                   "LUA_PATH": root + "?.lua"}
            env.update(extra or {})
            r = subprocess.run([lua, path], capture_output=True, text=True, env=env)
            sys.stderr.write(r.stderr)
            out = r.stdout.splitlines()
            for line in out:
                if line.startswith("ok:"):
                    print(line)
            return r.returncode, out

        # 1. A fresh install: setup-user's stubs in the user layer.
        home = os.path.join(tmp, "home")
        shutil.copytree(USER_LAYER_SKEL, os.path.join(home, ".config/simurvan"))
        rc, out = run(home)
        if rc != 0:
            return rc
        want = expected_log(machine, {s: "loaded" for s in SECTIONS})
        if not same_log(out, want, "fresh install"):
            return 1
        if any(l.startswith("PRINT ") for l in out):
            print("error: a fresh install printed: " + "; ".join(l for l in out if l.startswith("PRINT ")), file=sys.stderr)
            return 1
        if "BIND SUPER+B /usr/share/simurvan/bin/client-env /usr/share/simurvan/bin/open-app simurvan defaults open browser" not in out:
            print("error: SUPER+B does not open the browser chosen in Default apps through client-env (ADR 0259)", file=sys.stderr)
            return 1
        # ADR 0259: the terminal and the editor are the ones chosen in
        # Default apps, through one command, never a name of their own.
        for want in ("BIND SUPER+Return /usr/share/simurvan/bin/client-env simurvan here -- simurvan defaults open terminal",
                     "BIND SUPER+N /usr/share/simurvan/bin/client-env simurvan defaults open editor"):
            if want not in out:
                print("error: missing " + want, file=sys.stderr)
                return 1
        # ADR 0036: apps start with the machine's client environment. ADR
        # 0219: Files opens on the folder in front; `simurvan here` runs
        # under client-env and execs Nautilus, so Nautilus has its
        # environment (here.rs replaces itself, never clears it).
        # 0229: simurvan.action(id) is the dispatcher the key is bound to.
        if "ACTION by id true" not in out:
            print("error: simurvan.action(id) is not the dispatcher keys.lua bound (SUPER+E, SUPER+Q)", file=sys.stderr)
            return 1
        if "BIND SUPER+E /usr/share/simurvan/bin/client-env simurvan here --show -- simurvan defaults open files" not in out:
            print("error: SUPER+E does not open Nautilus through client-env", file=sys.stderr)
            return 1
        with open(os.path.join(ROOT, "crates/simurvan-cli/src/here.rs"), encoding="utf-8") as f:
            here_rs = f.read()
        if "env_clear" in here_rs or "env_remove" in here_rs or "cmd.exec()" not in here_rs:
            print("error: simurvan here must exec its program with client-env's environment", file=sys.stderr)
            return 1

        # A file chooser bigger than the screen stays on it: centred, never
        # taller or wider than the monitor (the dialog sat at y=-212, 1203x972,
        # run 153731463710).
        dialog = "WRULE ^xdg-desktop-portal-gtk$ float=true center=true max_size=monitor_w*0.9,monitor_h*0.9"
        if dialog not in out:
            print(f"error: the portal's file chooser is not kept on the screen: {[l for l in out if l.startswith('WRULE ^xdg')]}", file=sys.stderr)
            return 1
        print("ok: a file chooser floats centred and never larger than its screen")

        # ADR 0238: every screen, the one plugged in later too, comes up at
        # its native (preferred) mode: the rule for all screens says
        # "preferred", and no rule asks for the largest mode a screen lists
        # ("highres", "highrr"), which on a virtual GPU is above the window.
        mons = [l for l in out if l.startswith("MONITOR ")]
        if "MONITOR '' preferred" not in mons:
            print(f"error: the rule for every screen must be mode = \"preferred\": {mons}", file=sys.stderr)
            return 1
        above = [l for l in mons if l.split()[-1].startswith(("highres", "highrr"))]
        if above:
            print(f"error: a monitor rule asks for a mode above the native one: {above}", file=sys.stderr)
            return 1
        print("ok: every screen comes up at its native (preferred) mode")

        # 2. The user's own files: a later layer wins (apps before keys), a
        # missing file is silent, a broken one is printed and the rest loads.
        home2 = os.path.join(tmp, "home2")
        u = os.path.join(home2, ".config/simurvan")
        os.makedirs(u)
        with open(os.path.join(u, "apps.lua"), "w", encoding="utf-8") as f:
            f.write('simurvan.apps.browser = "firefox"\n')
        with open(os.path.join(u, "look.lua"), "w", encoding="utf-8") as f:
            f.write('error("boom")\n')
        with open(os.path.join(u, "rules.lua"), "w", encoding="utf-8") as f:
            f.write("hl.window_rule({ name = \n")
        rc, out = run(home2)
        if rc != 0:
            return rc
        states = {s: "missing" for s in SECTIONS}
        states.update(apps="loaded", look="broken", rules="broken")
        if not same_log(out, expected_log(machine, states), "the user's own files"):
            return 1
        printed = [l for l in out if l.startswith("PRINT ")]
        for name in ("look", "rules"):
            if not any(f"/.config/simurvan/{name}.lua" in l for l in printed):
                print(f"error: a broken user {name}.lua was not printed: {printed}", file=sys.stderr)
                return 1
        if len(printed) != 2:
            print(f"error: only the two broken files should print: {printed}", file=sys.stderr)
            return 1
        if "BIND SUPER+B /usr/share/simurvan/bin/client-env /usr/share/simurvan/bin/open-app firefox" not in out:
            print("error: the user's apps.lua did not win over the system's", file=sys.stderr)
            return 1
        print("ok: layers load system, machine, user in order; later wins; missing silent; broken printed")

        # ADR 0135 (audit UI-6): the desktop animates windows unless
        # appearance.reduced_motion (bin/session: SIMURVAN_REDUCED_MOTION=1);
        # the login screen's compositor never does.
        rc, out = run(home)
        if rc != 0:
            return rc
        if "ANIMATIONS simurvan.lua true" not in out or "ANIMATIONS hyprland.lua false" not in out:
            print(f"error: animations: {[l for l in out if l.startswith('ANIMATIONS')]}", file=sys.stderr)
            return 1
        rc, out = run(home, {"SIMURVAN_REDUCED_MOTION": "1"})
        if rc != 0:
            return rc
        if "ANIMATIONS simurvan.lua false" not in out:
            print(f"error: with reduced motion the desktop still animates: {[l for l in out if l.startswith('ANIMATIONS')]}", file=sys.stderr)
            return 1
        print("ok: no window animations with reduced motion")

        # ADR 0241: Simurvan's own motion, not the compositor's stock set:
        # only Simurvan's curves; every leaf it names quick (at most 260
        # ms), leaving quicker than arriving; the shell's own surfaces
        # never animate (no_anim, checked by their layer rules above).
        rc, out = run(home)
        anims = {l.split()[1]: l.split()[2:] for l in out if l.startswith("ANIM ")}
        curves = [l.split()[1] for l in out if l.startswith("CURVE ")]
        bad = []
        if not curves or any(not c.startswith("simurvan-") for c in curves):
            bad.append(f"curves {curves}")
        for leaf in ("global", "windowsIn", "windowsOut", "fadeIn", "fadeOut", "layersIn", "layersOut", "workspaces", "border"):
            if leaf not in anims or anims[leaf] == ["off"]:
                bad.append(f"{leaf} not set")
        for leaf, v in anims.items():
            if v != ["off"] and (float(v[0]) > 2.6 or not v[1].startswith("simurvan-")):
                bad.append(f"{leaf} {v}")
        for a, b in (("windowsOut", "windowsIn"), ("fadeOut", "fadeIn"), ("layersOut", "layersIn"), ("fadeLayersOut", "fadeLayersIn")):
            if a in anims and b in anims and float(anims[a][0]) >= float(anims[b][0]):
                bad.append(f"{a} not quicker than {b}")
        if anims.get("borderangle") != ["off"]:
            bad.append("borderangle must not spin")
        with open(os.path.join(SHARE, "hypr/look.lua"), encoding="utf-8") as f:
            look = f.read()
        if re.search(r'bezier = "(default|calm)"', look) or 'hl.curve("calm"' in look:
            bad.append("the stock or the old single curve is still used")
        for ns in ("simurvan-island", "simurvan-rail", "simurvan-wallpaper", "simurvan-cover"):
            if f'namespace = "^{ns}$" }}, no_anim = true' not in look:
                bad.append(f"{ns} animates")
        if bad:
            print("error: Simurvan's motion: " + "; ".join(bad), file=sys.stderr)
            return 1
        print(f"ok: Simurvan's own motion ({len(curves)} curves, {len(anims)} leaves), quick, leaving quicker than arriving")

        # 3. ADR 0074 (amended 2026-12-09, ISO E2E dual-boot run
        # 48300568058: a cursor on the night before the cover): in a session
        # greetd started, no cursor until the shell's cover has gone; shown
        # again when its layer closes, or by a 10 s timer when no cover
        # comes; never once the handoff is done (a reload later); never
        # outside such a session.
        if "CURSOR loaded nil" not in out:
            print("error: outside a session greetd started the cursor must not be touched: "
                  + "; ".join(l for l in out if l.startswith("CURSOR")), file=sys.stderr)
            return 1
        runtime = os.path.join(tmp, "run-user")
        os.makedirs(runtime)
        handoff = {"SIMURVAN_HANDOFF": "1", "XDG_RUNTIME_DIR": runtime}
        rc, out = run(home, dict(handoff, HANDOFF_PROBE="cover"))
        if rc != 0:
            return rc
        want = ["CURSOR loaded true", "CURSOR other-layer-closed true", "CURSOR cover-closed false"]
        if [l for l in out if l.startswith("CURSOR")] != want:
            print(f"error: the cursor behind the cover: {[l for l in out if l.startswith('CURSOR')]}, want {want}", file=sys.stderr)
            return 1
        rc, out = run(home, dict(handoff, HANDOFF_PROBE="timer"))
        if rc != 0:
            return rc
        # Two timers of the cover's limit: the cursor's and the helpers' (ADR 0076).
        want = ["TIMER oneshot 10000", "TIMER oneshot 10000", "CURSOR loaded true", "CURSOR timer false"]
        got = sorted(l for l in out if l.startswith(("CURSOR", "TIMER")))
        if got != sorted(want):
            print(f"error: the cursor when no cover comes: {got}, want {want}", file=sys.stderr)
            return 1
        with open(os.path.join(runtime, "simurvan-handoff-done"), "w", encoding="utf-8"):
            pass
        rc, out = run(home, dict(handoff, HANDOFF_PROBE="timer"))
        if rc != 0:
            return rc
        if [l for l in out if l.startswith(("CURSOR", "TIMER"))] != ["CURSOR loaded nil", "CURSOR timer nil"]:
            print(f"error: once the handoff is done the cursor must not be hidden again: {out}", file=sys.stderr)
            return 1
        # Audit UI-10: no runtime directory. The mark is never looked for in
        # /tmp, where any local user could make it (or keep it away): with
        # nowhere private for the mark, the handoff counts as done, as the
        # shell's cover does (HandoffCover.qml).
        rc, out = run(home, {"SIMURVAN_HANDOFF": "1", "HANDOFF_PROBE": "timer"})
        if rc != 0:
            return rc
        if [l for l in out if l.startswith(("CURSOR", "TIMER"))] != ["CURSOR loaded nil", "CURSOR timer nil"]:
            print(f"error: without XDG_RUNTIME_DIR the handoff must count as done (no /tmp mark): {[l for l in out if l.startswith(('CURSOR', 'TIMER'))]}", file=sys.stderr)
            return 1
        print("ok: no cursor behind the cover; back when it closes or after 10 s; once a session")

        # ADR 0181: bin/session asks Hyprland to keep the login screen's
        # frame until the cover (SIMURVAN_ADOPT_FRAME=simurvan-cover). While
        # the handoff is pending the request stands; once the cover has gone
        # (its mark), a Hyprland started again in that session has it
        # cleared, or it would wait 5 s for a cover that never comes.
        adopt = dict(handoff, SIMURVAN_ADOPT_FRAME="simurvan-cover")
        os.remove(os.path.join(runtime, "simurvan-handoff-done"))
        rc, out = run(home, adopt)
        if rc != 0:
            return rc
        if [l for l in out if l.startswith("ADOPT")]:
            print(f"error: the request to keep the frame must stand while the handoff is pending: {out}", file=sys.stderr)
            return 1
        with open(os.path.join(runtime, "simurvan-handoff-done"), "w", encoding="utf-8"):
            pass
        rc, out = run(home, adopt)
        if rc != 0:
            return rc
        if [l for l in out if l.startswith("ADOPT")] != ["ADOPT set ''"]:
            print(f"error: once the cover has gone the request to keep the frame must be cleared: {out}", file=sys.stderr)
            return 1
        rc, out = run(home, {"SIMURVAN_HANDOFF": "1", "XDG_RUNTIME_DIR": runtime})
        if rc != 0:
            return rc
        if [l for l in out if l.startswith("ADOPT")]:
            print(f"error: nothing to clear when nothing was asked: {out}", file=sys.stderr)
            return 1
        print("ok: the frame kept until the cover while the handoff is pending; never asked again once it has gone")

        # 4. ADR 0076: the shell first; the helpers once the cover has gone
        # (or after its limit), once; at once outside such a session.
        # ADR 0397: with the shell's own settings (client-env --shell).
        shell = "/usr/share/simurvan/bin/client-env --shell qs -p /usr/share/simurvan/shell"
        watch = "/usr/share/simurvan/bin/shell-watch"
        # ADR 0132 (audit UI-3): hypridle, the user service, before the
        # shell and never behind the cover.
        idle = ("systemctl --user import-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE; "
                "systemctl --user reset-failed simurvan-hypridle.service; "
                "systemctl --user restart simurvan-hypridle.service")
        # ADR 0194: the shell shows notifications; D-Bus starts mako only
        # when nothing else answers, so the desktop never starts it.
        # ADR 0323: the shell is the polkit agent; the desktop starts none.
        helpers = ["hyprsunset", "/usr/share/simurvan/bin/hardware-notice"]

        def execs(out):  # the desktop's own starts (other files exec other things)
            mine = set([idle, shell, watch] + helpers)
            return [l.split(" ", 2)[1:] for l in out if l.startswith("EXEC ") and l.split(" ", 2)[2] in mine]

        os.remove(os.path.join(runtime, "simurvan-handoff-done"))
        rc, out = run(home, dict(handoff, HANDOFF_PROBE="cover"))
        if rc != 0:
            return rc
        want = [["start", idle], ["start", shell], ["start", watch]] + [["cover-closed", h] for h in helpers]
        if execs(out) != want:
            print(f"error: behind the cover, the shell first and the helpers when it closes, once: {execs(out)}, want {want}", file=sys.stderr)
            return 1
        rc, out = run(home, dict(handoff, HANDOFF_PROBE="timer"))
        if rc != 0:
            return rc
        if execs(out) != [["start", idle], ["start", shell], ["start", watch]] + [["timer", h] for h in helpers]:
            print(f"error: when no cover comes, the helpers after its limit: {execs(out)}", file=sys.stderr)
            return 1
        for name, env in (("outside a session greetd started", {}), ("once the handoff is done", None)):
            if env is None:
                with open(os.path.join(runtime, "simurvan-handoff-done"), "w", encoding="utf-8"):
                    pass
                env = handoff
            rc, out = run(home, env)
            if rc != 0:
                return rc
            if execs(out) != [["start", idle], ["start", shell], ["start", watch]] + [["start", h] for h in helpers]:
                print(f"error: {name} everything starts with the desktop: {execs(out)}", file=sys.stderr)
                return 1
        if not any(l == "EXEC start systemctl --user stop simurvan-hypridle.service" for l in out):
            print("error: hypridle's unit is not stopped at hyprland.shutdown", file=sys.stderr)
            return 1
        print("ok: hypridle's unit, then the shell; the helpers when the cover closes or after its limit, once; at once otherwise")

        # Audit RX-UI-14: no cover ever came (no done mark), then the config
        # is read again. Not one helper starts twice, and once the limit has
        # run out the cursor is never hidden again.
        os.remove(os.path.join(runtime, "simurvan-handoff-done"))
        start = [["start", idle], ["start", shell], ["start", watch]]
        for probe, want, cursor in (
            ("reload", start + [["before-reload", h] for h in helpers],
             ["CURSOR loaded true", "CURSOR reload nil", "CURSOR after-reload nil"]),
            ("reload-early", start + [["reload", h] for h in helpers],
             ["CURSOR loaded true", "CURSOR reload true", "CURSOR after-reload false"]),
        ):
            rc, out = run(home, dict(handoff, HANDOFF_PROBE=probe))
            if rc != 0:
                return rc
            if execs(out) != want:
                print(f"error: a reload ({probe}) started the helpers again: {execs(out)}, want {want}", file=sys.stderr)
                return 1
            got = [l for l in out if l.startswith("CURSOR")]
            if got != cursor:
                print(f"error: the cursor after a reload ({probe}): {got}, want {cursor}", file=sys.stderr)
                return 1
        print("ok: a reload after or behind the cover's limit starts no helper twice and hides no cursor again")

        # 5. ADR 0078: Alt+Shift switches layouts only where there are two
        # or more. The machine layer above is a keyboard.lua written before
        # it ("de,ir", no options): it keeps its switch. The installer's
        # files now say their options; no file at all is US English alone.
        kbfile = os.path.join(root, "etc/simurvan/keyboard.lua")
        with open(kbfile, encoding="utf-8") as f:
            old_kb = f.read()

        def kb(text):
            if text is None:
                os.remove(kbfile)
            else:
                with open(kbfile, "w", encoding="utf-8") as f:
                    f.write(text)
            rc, out = run(home)
            if rc != 0:
                return None
            return [l for l in out if l.startswith("KB ")]

        new_kb = 'hl.config({\n    input = {\n        kb_layout = "%s",\n        kb_options = "%s",\n    },\n})\n'
        for text, want in (
            (old_kb, "KB de,ir grp:alt_shift_toggle"),
            (new_kb % ("de,ir", "grp:alt_shift_toggle"), "KB de,ir grp:alt_shift_toggle"),
            (new_kb % ("de", ""), "KB de "),
            (new_kb % ("us,ru", "grp:alt_shift_toggle"), "KB us,ru grp:alt_shift_toggle"),
            ('hl.config({ input = { kb_layout = "us" } })\n', "KB us nil"),
            (None, "KB us nil"),
        ):
            got = kb(text)
            if got != [want]:
                print(f"error: keyboard {text!r}: {got}, want {want!r}", file=sys.stderr)
                return 1
        with open(kbfile, "w", encoding="utf-8") as f:
            f.write(old_kb)
        print("ok: Alt+Shift only with two layouts or more; an older two-layout keyboard.lua keeps it; no file is us alone")

        # 6. Audit UI-2 / RC-21: a screen the user gave a rule of their own
        # keeps it. `monitors apply` (start, hot-plug, reload) is told to
        # leave it alone, and the screens it does scale keep the mode they
        # have now; a neighbour moves only to stay beside them.
        if simurvan:
            rc = monitors_user_rule_wins(tmp, home, run, simurvan)
            if rc != 0:
                return rc
            print("ok: a screen with the user's own rule is left alone; the others keep their mode, and a neighbour stays beside a resized screen")

        # The user's entry file must require the system part and stay
        # tolerant of a missing user.lua.
        with open(USER_SKEL, encoding="utf-8") as f:
            user = f.read()
        for needle in ('require("/usr/share/simurvan/hypr/simurvan")', 'pcall(require, "user")'):
            if needle not in user:
                print(f"error: {USER_SKEL} lacks {needle}", file=sys.stderr)
                return 1
        luac = "luac5.4" if shutil.which("luac5.4") else "luac"
        for f in [USER_SKEL] + [os.path.join(USER_LAYER_SKEL, n) for n in sorted(os.listdir(USER_LAYER_SKEL)) if n.endswith(".lua")]:
            r = subprocess.run([luac, "-p", "-o", os.devnull, f])
            if r.returncode != 0:
                return r.returncode
    return 0


# What `hyprctl -j monitors` says in the monitors test: the user's laptop
# panel at a mode and place they chose, and a 27" 4K monitor right of it
# at 60 Hz (not its preferred 144 Hz) and scale 1.
HYPRCTL_MONITORS = [
    {"id": 0, "name": "eDP-1", "description": "BOE 0x0BCA", "width": 2560, "height": 1600,
     "refreshRate": 165.0, "x": 0, "y": 0, "physicalWidth": 302, "physicalHeight": 189,
     "scale": 1.25, "disabled": False},
    {"id": 1, "name": "DP-1", "description": "Dell Inc. DELL U2723QE 1234", "width": 3840, "height": 2160,
     "refreshRate": 59.997, "x": 2048, "y": 0, "physicalWidth": 600, "physicalHeight": 340,
     "scale": 1.0, "disabled": False},
]

FAKE_HYPRCTL = """#!/bin/sh
# Stands in for hyprctl: answers -j monitors, logs every eval.
case "$1 $2" in
  "-j monitors") cat "$HYPRCTL_JSON" ;;
  eval\\ *) printf '%s\\n' "$2" >>"$HYPRCTL_LOG"; echo ok ;;
  *) echo "fake hyprctl: $*" >&2; exit 2 ;;
esac
"""


def monitors_user_rule_wins(tmp, home, run, simurvan):
    """The desktop's `monitors apply` commands, as the monitors section
    runs them, against a stand-in hyprctl: with no rule of the user's every
    screen may be scaled; with the user's own rule for eDP-1 that screen is
    never touched; a screen that is scaled keeps its mode, and a screen
    beside one whose size changed stays beside it (audit RC-21)."""
    bindir = os.path.join(tmp, "monitors-bin")
    os.makedirs(bindir)
    os.symlink(os.path.abspath(simurvan), os.path.join(bindir, "simurvan"))
    with open(os.path.join(bindir, "hyprctl"), "w", encoding="utf-8") as f:
        f.write(FAKE_HYPRCTL)
    os.chmod(os.path.join(bindir, "hyprctl"), 0o755)
    json_path = os.path.join(tmp, "monitors.json")
    with open(json_path, "w", encoding="utf-8") as f:
        json.dump(HYPRCTL_MONITORS, f)

    def applies(out):
        return sorted({l.split(" ", 2)[2] for l in out if l.startswith("EXEC ") and "monitors apply" in l})

    def evals(cmd):
        log = os.path.join(tmp, "hyprctl-eval.log")
        if os.path.exists(log):
            os.remove(log)
        env = dict(os.environ, PATH=bindir + ":" + os.environ.get("PATH", ""),
                   HYPRCTL_JSON=json_path, HYPRCTL_LOG=log)
        r = subprocess.run(["sh", "-c", cmd], capture_output=True, text=True, env=env)
        if r.returncode != 0:
            return None, r.stderr.strip()
        if not os.path.exists(log):
            return [], ""
        with open(log, encoding="utf-8") as f:
            return f.read().splitlines(), ""

    failed = False
    rc, out = run(home)
    if rc != 0:
        return rc
    if applies(out) != ["simurvan monitors apply"]:
        print(f"error: with no rule of the user's, the desktop runs: {applies(out)}", file=sys.stderr)
        failed = True
    # Both screens differ from the scale their size asks for (eDP-1: 1.6,
    # DP-1: 1.5): with no user rule both are scaled, each at its own mode.
    # DP-1 touched eDP-1's right edge (2560 / 1.25 = 2048) and still does
    # at eDP-1's new width (2560 / 1.6 = 1600): no gap (audit RC-21).
    want = [
        'hl.monitor({ output = "DP-1", mode = "3840x2160@59.997", position = "1600x0", scale = 1.5 })',
        'hl.monitor({ output = "eDP-1", mode = "2560x1600@165", position = "0x0", scale = 1.6 })',
    ]
    # With the user's own eDP-1 rule, eDP-1 keeps its size, so DP-1 keeps
    # its place.
    want_user = [
        'hl.monitor({ output = "DP-1", mode = "3840x2160@59.997", position = "2048x0", scale = 1.5 })',
    ]
    got, why = evals("simurvan monitors apply")
    if got is None or sorted(got) != want:
        print(f"error: monitors apply must keep each screen's mode and place: {got or why}, want {want}", file=sys.stderr)
        failed = True

    home3 = os.path.join(tmp, "home-monitors")
    u = os.path.join(home3, ".config/simurvan")
    os.makedirs(u)
    with open(os.path.join(u, "monitors.lua"), "w", encoding="utf-8") as f:
        f.write('hl.monitor({ output = "eDP-1", mode = "2560x1600@165", position = "0x0", scale = 1.25 })\n')
    rc, out = run(home3)
    if rc != 0:
        return rc
    cmds = applies(out)
    if cmds != ["simurvan monitors apply --skip 'eDP-1'"]:
        print(f"error: the user's own rule for eDP-1 is not passed on: {cmds}", file=sys.stderr)
        failed = True
    got, why = evals(cmds[0]) if len(cmds) == 1 else (None, f"{len(cmds)} commands")
    if got is None or got != want_user:
        print(f"error: with the user's own eDP-1 rule, monitors apply sent {got or why}, want {want_user}", file=sys.stderr)
        failed = True
    return 1 if failed else 0


def make_machine_layer(tmp, root, simurvan):
    """A root whose /usr/share/simurvan is the checkout's and whose
    /etc/simurvan is what the installer and `simurvan machine detect` write
    on a VMware machine with a 14" laptop panel. Returns which machine files
    exist."""
    os.makedirs(os.path.join(root, "usr/share"))
    os.symlink(SHARE, os.path.join(root, "usr/share/simurvan"))
    etc = os.path.join(root, "etc/simurvan")
    os.makedirs(etc)
    with open(os.path.join(etc, "keyboard.lua"), "w", encoding="utf-8") as f:
        f.write('hl.config({\n    input = {\n        kb_layout = "de,ir",\n    },\n})\n')
    if simurvan:
        sysd = os.path.join(root, "sys/class/drm")
        dev = os.path.join(sysd, "card0/device")
        os.makedirs(dev)
        drv = os.path.join(root, "sys/bus/pci/drivers/vmwgfx")
        os.makedirs(drv)
        os.symlink(drv, os.path.join(dev, "driver"))
        with open(os.path.join(dev, "vendor"), "w") as f:
            f.write("0x15ad\n")
        # ADR 0242: what hypr/gpu.lua reads.
        with open(os.path.join(dev, "uevent"), "w") as f:
            f.write("DRIVER=vmwgfx\nPCI_CLASS=30000\nPCI_ID=15AD:0405\n")
        conn = os.path.join(sysd, "card0-eDP-1")
        os.makedirs(conn)
        with open(os.path.join(conn, "status"), "w") as f:
            f.write("connected\n")
        with open(os.path.join(conn, "modes"), "w") as f:
            f.write("1920x1080\n")
        edid = bytearray(128)
        edid[:8] = bytes([0, 255, 255, 255, 255, 255, 255, 0])
        edid[21], edid[22] = 31, 17
        with open(os.path.join(conn, "edid"), "wb") as f:
            f.write(edid)
        subprocess.run([simurvan, "machine", "detect", "--root", root], check=True, capture_output=True)
        for name, needle in (("monitors.lua", 'output = "eDP-1"'), ("env.lua", "no_hardware_cursors"),
                             ("client.env", "LIBGL_ALWAYS_SOFTWARE=1")):
            with open(os.path.join(etc, name), encoding="utf-8") as f:
                if needle not in f.read():
                    raise SystemExit(f"error: machine detect wrote no {needle} in {name}")
        # Hyprland itself never draws in software (ADR 0036).
        with open(os.path.join(etc, "env.lua"), encoding="utf-8") as f:
            if "LIBGL_ALWAYS_SOFTWARE" in f.read():
                raise SystemExit("error: env.lua (Hyprland's own environment) sets LIBGL_ALWAYS_SOFTWARE")
    else:
        print("note: no simurvan binary; the machine layer has only keyboard.lua", file=sys.stderr)
    return {n[:-4] for n in os.listdir(etc) if n.endswith(".lua")}


def expected_log(machine, user_states):
    """The load order: every desktop section, system then machine (the
    installer's keyboard first in input) then user; then the login screen's
    machine sections."""
    def m(file):
        return "loaded" if file in machine else "missing"

    log = []
    for s in SECTIONS:
        log.append(f"LOG {s} system {s} loaded")
        if s == "input":
            log.append(f"LOG input machine keyboard {m('keyboard')}")
        log.append(f"LOG {s} machine {s} {m(s)}")
        log.append(f"LOG {s} user {s} {user_states[s]}")
    log.append(f"LOG monitors machine monitors {m('monitors')}")
    log.append(f"LOG env machine env {m('env')}")
    log.append(f"LOG input machine keyboard {m('keyboard')}")
    log.append(f"LOG input machine input {m('input')}")
    return log


def same_log(out, want, what):
    got = [l for l in out if l.startswith("LOG ")]
    if got != want:
        print(f"error: layer order ({what}):", file=sys.stderr)
        for g, w in zip(got + [""] * len(want), want + [""] * len(got)):
            mark = "  " if g == w else "! "
            print(f"  {mark}got {g!r:48} want {w!r}", file=sys.stderr)
        return False
    return True


if __name__ == "__main__":
    sys.exit(main())
