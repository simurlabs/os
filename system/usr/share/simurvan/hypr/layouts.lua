-- Simurvan: window layouts (ADR 0370). Read-only, sealed by MANIFEST.sha256.
--
-- Five layouts with plain names, four of them engines built into the
-- Hyprland we ship (0.57), the fifth our own mode made of window rules;
-- nothing to install, no plugin:
--
--   tile    dwindle     every window a fair share (the default)
--   main    master      one big window, the rest stacked beside it
--   scroll  scrolling   columns on a strip that slides
--   stack   monocle     one window fills, the others wait behind it
--   float   (rules)     windows keep their own size and overlap
--
-- Each workspace keeps its own pick, by its number, in
-- $XDG_STATE_HOME/simurvan/layouts.json, written by `simurvan layouts`
-- (Rust, the one owner: it locks, applies through simurvan_layout_set
-- below, reads Hyprland back and undoes a switch that did not hold).
-- Every read of the config puts every pick back: a rule `hyprctl eval`
-- added is gone after `hyprctl reload`. Workspaces are named by their bare
-- number; Hyprland 0.57 no longer matches a `name:` selector here.
--
-- A workspace made with no pick takes its screen's layout once (wide
-- Scroll, tall Main, else Tile; the settings layer below says which), and
-- `simurvan layouts adopt` keeps it, so it never changes under you.
--
-- The settings are a layer like the shell's (ADR 0028): the system's
-- shell/settings/layouts.json, then /etc/simurvan/layouts.json, then
-- ~/.config/simurvan/layouts.json, a later one winning key by key.

local M = {}

M.names = { "tile", "main", "scroll", "stack", "float" }
M.engines = { tile = "dwindle", main = "master", scroll = "scrolling", stack = "monocle", float = "dwindle" }
-- The switch's own keys while it is open (a submap).
M.submap = "simurvan-layouts"
-- Marks a window Float floated, so leaving Float tiles only those.
M.mark = "simurvan-float"

local root = os.getenv("SIMURVAN_ROOT") or ""
local function home() return os.getenv("HOME") or "" end
local function env_dir(name, fallback)
    local x = os.getenv(name)
    if x and x ~= "" then return x end
    return home() .. fallback
end

M.paths = {
    settings = {
        root .. "/usr/share/simurvan/shell/settings/layouts.json",
        root .. "/etc/simurvan/layouts.json",
        env_dir("XDG_CONFIG_HOME", "/.config") .. "/simurvan/layouts.json",
    },
    state = env_dir("XDG_STATE_HOME", "/.local/state") .. "/simurvan/layouts.json",
}

-- Read with loadfile: while a section loads, require finds only that
-- section's own file (layers.lua).
local function chunk(name)
    local f = loadfile(root .. "/usr/share/simurvan/hypr/" .. name .. ".lua")
    if not f then return nil end
    local ok, v = pcall(f)
    if ok then return v end
    return nil
end
-- An object Hyprland hands to Lua: a table, or userdata in Hyprland 0.57
-- (HL.Workspace, HL.Monitor, HL.Window); both are read by field.
local function obj(v)
    local t = type(v)
    return t == "table" or t == "userdata"
end
local json = chunk("json")
local function read_json(path)
    if not json then return nil end
    local ok, v = pcall(json.read, path)
    if ok and type(v) == "table" then return v end
    return nil
end

local function valid(name) return type(name) == "string" and M.engines[name] ~= nil end
local function or_tile(name) if valid(name) then return name end return "tile" end
M.valid = valid

-- The settings, every layer read again (a change on the page is seen at
-- the next read; `simurvan layouts config` asks for one).
local fallback = { wide = "scroll", tall = "main", other = "tile", single = "centred", dialogs = true }
function M.settings()
    local s = {}
    for k, v in pairs(fallback) do s[k] = v end
    for _, path in ipairs(M.paths.settings) do
        local layer = read_json(path)
        if layer then
            -- A layout it does not know is Tile (as everywhere).
            for _, k in ipairs({ "wide", "tall", "other" }) do
                if layer[k] ~= nil then s[k] = or_tile(layer[k]) end
            end
            if layer.single == "centred" or layer.single == "full" then s.single = layer.single end
            if type(layer.dialogs) == "boolean" then s.dialogs = layer.dialogs end
        end
    end
    return s
end

-- Every workspace's pick, as kept: { ["3"] = "scroll" }. A name it does
-- not know is Tile; a broken file is no picks.
function M.read_picks()
    local picks = {}
    local state = read_json(M.paths.state)
    if state and type(state.workspaces) == "table" then
        for id, name in pairs(state.workspaces) do
            local n = tonumber(id)
            if n and n > 0 and n == math.floor(n) then picks[tostring(math.floor(n))] = or_tile(name) end
        end
    end
    return picks
end

-- A screen's shape: "wide" (2.1:1 or wider: 21:9, 32:9), "tall"
-- (portrait, also a screen turned on its side) or "other".
function M.shape(mon)
    if not obj(mon) then return "other" end
    local w, h = tonumber(mon.width), tonumber(mon.height)
    if not w or not h or w <= 0 or h <= 0 then return "other" end
    local t = tonumber(mon.transform) or 0
    if t % 2 == 1 then w, h = h, w end
    if h > w then return "tall" end
    if w / h >= 2.1 then return "wide" end
    return "other"
end

M.picks = {}
local float_rules = {}

-- Hyprland's rules for one workspace's layout.
function M.rule(id, name, shape)
    name = or_tile(name)
    local r = { workspace = id, layout = M.engines[name] }
    -- Main on a tall screen: the main window on top.
    if name == "main" and shape == "tall" then r.layout_opts = { orientation = "top" } end
    hl.workspace_rule(r)
    if name == "float" or float_rules[id] then
        float_rules[id] = true
        hl.window_rule({ name = "simurvan-layout-float-" .. id, enabled = name == "float", match = { workspace = id }, float = true })
    end
end

local function workspace(id)
    local ok, ws = pcall(hl.get_workspace, tonumber(id))
    if ok and obj(ws) then return ws end
    return nil
end
local function shape_of(id)
    local ws = workspace(id)
    return M.shape(ws and ws.monitor)
end

local function marked(w)
    local tags = w.tags
    if type(tags) == "string" then
        for t in tags:gmatch("[^%s,]+") do
            if t == M.mark or t == M.mark .. "*" then return true end
        end
    elseif type(tags) == "table" then
        for _, t in ipairs(tags) do
            if t == M.mark or t == M.mark .. "*" then return true end
        end
    end
    return false
end
local function windows(id)
    local ok, list = pcall(hl.get_workspace_windows, tonumber(id))
    if ok and type(list) == "table" then return list end
    return {}
end

-- One workspace's layout now: `simurvan layouts set` calls it through
-- `hyprctl eval 'simurvan_layout_set("3", "scroll")'`, after keeping it.
-- Entering Float floats every tiled window and marks it; leaving Float
-- tiles only the marked ones (yours floated with SUPER+T stay floating).
function M.set(id, name)
    id = tostring(id)
    name = or_tile(name)
    local before = M.picks[id]
    M.picks[id] = name
    -- Float, again too: windows tiled since (SUPER+T) float again;
    -- floating ones are left as they are.
    if name == "float" then
        M.rule(id, name, shape_of(id))
        for _, w in ipairs(windows(id)) do
            if not w.floating then
                hl.dispatch(hl.dsp.window.float({ action = "enable", window = w }))
                hl.dispatch(hl.dsp.window.tag({ tag = "+" .. M.mark, window = w }))
            end
        end
        return
    end
    if before == "float" and name ~= "float" then
        for _, w in ipairs(windows(id)) do
            if w.floating and marked(w) then
                hl.dispatch(hl.dsp.window.float({ action = "disable", window = w }))
                hl.dispatch(hl.dsp.window.tag({ tag = "-" .. M.mark, window = w }))
            end
        end
    end
    M.rule(id, name, shape_of(id))
end

-- The dialogs (hypr/dialogs.lua): rules made from one list.
local function escape(s) return (s:gsub("[%^%$%(%)%.%[%]%*%+%?%|\\{}]", "\\%0")) end
local function any_of(list)
    local parts = {}
    for _, s in ipairs(list or {}) do parts[#parts + 1] = escape(s) end
    return "^(" .. table.concat(parts, "|") .. ")$"
end
M.dialogs = chunk("dialogs") or { classes = {}, titles = {}, pip = {} }
function M.is_dialog(w)
    if not obj(w) then return false end
    for _, c in ipairs(M.dialogs.classes or {}) do if w.class == c then return true end end
    for _, t in ipairs(M.dialogs.titles or {}) do if w.title == t then return true end end
    for _, t in ipairs(M.dialogs.pip or {}) do if w.title == t then return true end end
    return false
end
function M.dialog_rules(on)
    local fit = { "monitor_w*0.9", "monitor_h*0.9" }
    if #(M.dialogs.classes or {}) > 0 then
        hl.window_rule({ name = "simurvan-dialog-classes", enabled = on, match = { class = any_of(M.dialogs.classes) },
            float = true, center = true, max_size = fit })
    end
    if #(M.dialogs.titles or {}) > 0 then
        hl.window_rule({ name = "simurvan-dialog-titles", enabled = on, match = { title = any_of(M.dialogs.titles) },
            float = true, center = true, max_size = fit })
    end
    if #(M.dialogs.pip or {}) > 0 then
        -- A quarter of the screen's width, in the corner over the bar's
        -- other side, pinned on every workspace, in its own shape.
        hl.window_rule({ name = "simurvan-pip", enabled = on, match = { title = any_of(M.dialogs.pip) },
            float = true, pin = true, keep_aspect_ratio = true,
            size = { "monitor_w*0.25", "monitor_w*0.140625" },
            move = { "monitor_w-window_w-24", "monitor_h-window_h-56" } })
    end
end

-- One window on a wide screen: centred at 16:9 (layout-wide, Hyprland
-- 0.54+). The ratio is one for every screen, so it is on only while no
-- screen is tall or squarer than 3:2, where it would box the window; the
-- tolerance leaves 16:10, 16:9 and 3:2 screens untouched.
function M.single()
    local s = M.settings()
    local on = s.single == "centred"
    local ok, mons = pcall(hl.get_monitors)
    if on and ok and type(mons) == "table" then
        for _, m in ipairs(mons) do
            local w, h = tonumber(m.width), tonumber(m.height)
            if w and h and w > 0 and h > 0 then
                if (tonumber(m.transform) or 0) % 2 == 1 then w, h = h, w end
                if w / h < 1.45 then on = false end
            end
        end
    end
    hl.config({ layout = {
        single_window_aspect_ratio = on and { 16, 9 } or { 0, 0 },
        single_window_aspect_ratio_tolerance = 0.08,
    } })
end

-- A workspace with no pick: its screen's layout, kept.
local function adopt(ws, mon)
    if not obj(ws) or ws.special then return end
    local n = tonumber(ws.id)
    if not n or n <= 0 then return end
    local id = tostring(math.floor(n))
    if M.picks[id] then return end
    local shape = M.shape(mon or ws.monitor)
    local name = M.settings()[shape] or "tile"
    M.picks[id] = name
    M.rule(id, name, shape)
    hl.exec_cmd("simurvan layouts adopt " .. id .. " " .. name)
end

-- A workspace made: a pick it has takes its screen's shape now (at
-- start the workspace was not there, so the pick was put back as on an
-- "other" screen: a Main on a tall screen lost its main window on top);
-- one with no pick takes its screen's layout.
local function made(ws)
    if not obj(ws) or ws.special then return end
    local n = tonumber(ws.id)
    if not n or n <= 0 then return end
    local id = tostring(math.floor(n))
    if M.picks[id] then
        M.rule(id, M.picks[id], M.shape(ws.monitor))
    else
        adopt(ws)
    end
end

-- ------------------------------------------------------- the switch
-- SUPER+Y opens it with the next layout lit (SUPER+SHIFT+Y the one
-- before). Y or the arrows move the light; letting go of SUPER, or
-- Enter, applies it; Esc, or any other key, cancels. The shell draws it
-- from the events posted here ("custom>>simurvan-layouts ..."), and
-- the keys work the same when the shell is not running.
local sw = nil
local function post(what) hl.dispatch(hl.dsp.event(M.submap .. " " .. what)) end
local function index(name)
    for i, n in ipairs(M.names) do if n == name then return i end end
    return 1
end
local function stop()
    if sw and sw.timer then pcall(function() sw.timer:set_enabled(false) end) end
    sw = nil
    hl.dispatch(hl.dsp.submap("reset"))
    post("close")
end
local function active_id()
    local ok, ws = pcall(hl.get_active_workspace)
    if not ok or not obj(ws) or ws.special then return nil end
    local n = tonumber(ws.id)
    if not n or n <= 0 then return nil end
    return tostring(math.floor(n))
end
function M.open(by, held, on)
    if sw then return M.step(by) end
    local id = on or active_id()
    if not id then return end
    local current = M.picks[id] or "tile"
    local lit = (index(current) - 1 + by) % #M.names + 1
    sw = { id = id, current = current, lit = lit, held = held, started = os.time() }
    hl.dispatch(hl.dsp.submap(M.submap))
    post("open " .. id .. " " .. current .. " " .. M.names[lit])
    if held then
        -- SUPER let go: polled while the switch is open only, since a
        -- release bind for a modifier misses a quick tap.
        sw.timer = hl.timer(function()
            if not sw then return end
            local down = hl.is_key_down("Super_L") == true or hl.is_key_down("Super_R") == true
            if not down then M.apply() elseif os.time() - sw.started > 15 then M.cancel() end
        end, { timeout = 60, type = "repeat" })
    end
end
function M.step(by)
    if not sw then return end
    sw.lit = (sw.lit - 1 + by) % #M.names + 1
    post("lit " .. M.names[sw.lit])
end
function M.apply()
    if not sw then return end
    local id, name = sw.id, M.names[sw.lit]
    stop()
    hl.exec_cmd("simurvan layouts set --workspace " .. id .. " " .. name)
end
function M.cancel()
    if sw then stop() end
end
-- From the shell (`Hyprland.dispatch`): each returns a dispatcher that
-- does nothing more, as hl.dispatch wants one.
-- The bar's glyph names its own screen's workspace (by its bare number);
-- without one, the workspace in front.
function M.from_bar(id)
    if id == nil then
        M.open(1, false)
    elseif tostring(id):match("^[1-9]%d*$") then
        M.open(1, false, tostring(id))
    end
    return hl.dsp.no_op()
end
-- The pointer lit a layout on the switch: letting go of SUPER, or Enter,
-- applies that one.
function M.light(name)
    if sw and valid(name) and M.names[sw.lit] ~= name then
        sw.lit = index(name)
        post("lit " .. name)
    end
    return hl.dsp.no_op()
end
function M.choose(name)
    if sw and valid(name) then
        sw.lit = index(name)
        M.apply()
    end
    return hl.dsp.no_op()
end
function M.close()
    M.cancel()
    return hl.dsp.no_op()
end

-- Narrower and wider (SUPER+[ and SUPER+]), one pair for every layout.
function M.size(by)
    local id = active_id()
    local name = id and M.picks[id] or "tile"
    if name == "main" then
        hl.dispatch(hl.dsp.layout(by < 0 and "mfact -0.05" or "mfact +0.05"))
    elseif name == "scroll" then
        hl.dispatch(hl.dsp.layout(by < 0 and "colresize -conf" or "colresize +conf"))
    elseif name == "stack" then
        hl.dispatch(hl.dsp.layout(by < 0 and "cycleprev" or "cyclenext"))
    else
        local ok, mon = pcall(hl.get_active_monitor)
        local w = 1280
        if ok and obj(mon) and tonumber(mon.width) then
            w = tonumber(mon.width) / (tonumber(mon.scale) or 1)
            if (tonumber(mon.transform) or 0) % 2 == 1 then w = tonumber(mon.height) / (tonumber(mon.scale) or 1) end
        end
        local step = math.floor(w * 0.05 + 0.5)
        hl.dispatch(hl.dsp.window.resize({ x = by < 0 and -step or step, y = 0, relative = true }))
    end
end

-- What keys.lua binds (actions.json's hl:layouts, hl:layoutsback,
-- hl:narrower, hl:wider).
function M.keys(what)
    if what == "next" then return function() M.open(1, true) end end
    if what == "back" then return function() M.open(-1, true) end end
    if what == "narrower" then return function() M.size(-1) end end
    if what == "wider" then return function() M.size(1) end end
    return nil
end

local function bind_switch()
    hl.define_submap(M.submap, function()
        local step = function(by) return function() M.step(by) end end
        for _, chord in ipairs({ "SUPER + Y", "Y", "SUPER + Right", "Right", "SUPER + Down", "Down", "SUPER + L", "SUPER + J" }) do
            hl.bind(chord, step(1))
        end
        for _, chord in ipairs({ "SUPER + SHIFT + Y", "SHIFT + Y", "SUPER + Left", "Left", "SUPER + Up", "Up", "SUPER + H", "SUPER + K" }) do
            hl.bind(chord, step(-1))
        end
        hl.bind("Return", M.apply)
        hl.bind("SUPER + Return", M.apply)
        hl.bind("Escape", M.cancel)
        hl.bind("SUPER + Escape", M.cancel)
        hl.bind("catchall", M.cancel)
    end)
end

-- Every read of the config.
function M.load()
    M.picks = M.read_picks()
    float_rules = {}
    sw = nil
    for id, name in pairs(M.picks) do M.rule(id, name, shape_of(id)) end
    M.dialog_rules(M.settings().dialogs ~= false)
    M.single()
    bind_switch()
    _G.simurvan_layout_set = M.set
    hl.on("workspace.created_early", function(ws) made(ws) end)
    hl.on("workspace.created", function(ws) made(ws) end)
    hl.on("config.reloaded", function()
        local ok, list = pcall(hl.get_workspaces)
        if ok and type(list) == "table" then
            for _, ws in ipairs(list) do adopt(ws) end
        end
    end)
    hl.on("monitor.added", function() M.single() end)
    hl.on("monitor.removed", function() M.single() end)
    -- A window opened on a Float workspace was floated by its rule: marked,
    -- so leaving Float tiles it again. A dialog stays a dialog.
    hl.on("window.open", function(w)
        if not obj(w) or not w.floating or M.is_dialog(w) then return end
        local ws = w.workspace
        local n = obj(ws) and tonumber(ws.id) or nil
        if n and M.picks[tostring(math.floor(n))] == "float" then
            hl.dispatch(hl.dsp.window.tag({ tag = "+" .. M.mark, window = w }))
        end
    end)
end

-- `simurvan layouts config` changed the settings: the dialogs and one
-- window on a wide screen read again.
function M.reread()
    M.dialog_rules(M.settings().dialogs ~= false)
    M.single()
end

return M
