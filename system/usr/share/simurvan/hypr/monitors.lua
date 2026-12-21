-- Simurvan: monitors (system layer). Every screen at its preferred mode,
-- placed side by side automatically.
--
-- Scale comes from the screen's real size (DPI), so text has about the
-- same size on every screen. The machine layer (/etc/simurvan/monitors.lua,
-- written by `simurvan machine detect` at install and at every boot) sets
-- it for each screen connected then; a screen plugged in later is scaled
-- when it appears by `simurvan monitors apply`, at the mode it has then; a
-- screen that touched its edge moves to keep touching it (ADR 0150).
-- Hyprland's own guess is the fallback for a screen that reports
-- no size.
--
-- Your own monitor lines go in ~/.config/simurvan/monitors.lua and always
-- win: a screen you give a rule in a file of ~/.config/simurvan is never
-- scaled by `monitors apply` (audit UI-2). Set simurvan.monitors.auto =
-- false there to have no screen scaled for you. (A rule in the older
-- ~/.config/hypr/user.lua is read after the layers and is not seen here;
-- move it to ~/.config/simurvan/monitors.lua.)

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

simurvan.monitors.auto = true
-- With the lid closed and another screen on, the laptop's own panel is
-- off (hypr/lid.lua, ADR 0160). Set it to false in your monitors.lua to
-- keep the panel on.
simurvan.monitors.lid = true
-- The screens turned off in the Display panel (its block in your
-- monitors.lua: simurvan.monitors.off["HDMI-A-1"] = true). Like the lid,
-- off only while another screen is on (hypr/lid.lua, ADR 0254).
simurvan.monitors.off = {}

-- The outputs of the user's own rules, as `--skip` gives them to
-- `monitors apply`. Every hl.monitor is seen here, and the loader says
-- which layer is being read (simurvan.layer): a rule read in the user
-- layer is yours; the rules `monitors apply` sends later with hyprctl
-- eval are read in no layer, so they are never taken for yours.
simurvan.monitors.user = {}

-- One wrapper per hl table: a reload reads this file again with the same
-- hl, so the function Hyprland gave is kept aside once and never wrapped
-- twice.
local wrap = rawget(_G, "simurvan_monitor_wrap")
if wrap == nil or hl.monitor ~= wrap.wrapped then
    wrap = { hyprland = hl.monitor }
    wrap.wrapped = function(rule)
        if wrap.record and type(rule) == "table" and type(rule.output) == "string" then
            wrap.record(rule.output)
        end
        return wrap.hyprland(rule)
    end
    _G.simurvan_monitor_wrap = wrap
    hl.monitor = wrap.wrapped
end
local user = simurvan.monitors.user
wrap.record = function(output)
    if simurvan.layer == "user" then
        user[output] = true
    end
end

-- A word for sh -c, as hl.exec_cmd runs it: in single quotes.
local function quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function apply()
    if not simurvan.monitors.auto then return end
    local skip = {}
    for output in pairs(user) do skip[#skip + 1] = output end
    table.sort(skip)
    local cmd = "simurvan monitors apply"
    for _, output in ipairs(skip) do cmd = cmd .. " --skip " .. quote(output) end
    hl.exec_cmd(cmd)
end
hl.on("hyprland.start", apply)
hl.on("monitor.added", apply)
-- A rule set by `monitors apply` lasts until the config is read again.
hl.on("config.reloaded", apply)
