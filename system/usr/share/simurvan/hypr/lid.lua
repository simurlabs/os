-- Simurvan: the lid (ADR 0160), for the desktop (monitors.lua) and the
-- login screen (greeter/hyprland.lua); and the screens the person turned
-- off in the Display panel (ADR 0254), on the same rule: off only while
-- another screen is on.
--
-- With the lid closed and another screen on, the laptop's own panel is
-- turned off: the windows, the shell and the login screen are on the
-- other screens. logind does nothing for a docked laptop's lid
-- (HandleLidSwitchDocked=ignore), so without this the panel stayed on
-- under the closed lid and the login screen was often drawn on it.
--
-- The panel is turned off only while another screen is on, so a closed lid
-- never leaves Hyprland with no screen: the other screen unplugged or
-- turned off, the panel comes back at once. It comes back by reading the
-- config again (`hyprctl reload`), so it has every rule the layers give it
-- (the machine's scale, the user's own line), and `simurvan monitors
-- apply` runs after that read as after any other (ADR 0150).
--
-- What the lid is: the switch's event (Hyprland's "Lid Switch" device),
-- else logind's LidClosed, asked by bin/lid-state when Hyprland starts
-- (the lid may already be closed), at every config read, and whenever a
-- screen comes or goes. It answers with `hyprctl eval
-- 'simurvan_lid(true|false)'`.

local M = {}

-- A laptop's own panel, by its connector: `simurvan`'s is_internal
-- (crates/simurvan-cli/src/machine.rs) and the login screen's
-- (shell/greeter/Screens.js) name the same three.
M.prefixes = { "eDP", "LVDS", "DSI" }
function M.internal(name)
    for _, prefix in ipairs(M.prefixes) do
        if name:sub(1, #prefix) == prefix then return true end
    end
    return false
end

M.ask = "/usr/share/simurvan/bin/lid-state"

-- The screens turned off since the config was last read: a read gives
-- every screen its rule back (the rules `hyprctl eval` added are gone
-- with it).
local off = {}

-- The lid as last told (nil: never told).
M.closed = nil

-- A screen to be off now: a laptop panel under a closed lid (when the
-- lid is wanted), or one the person turned off in the Display panel
-- (simurvan.monitors.off, ADR 0254).
local function wanted_off(name)
    if M.closed and M.wanted() and M.internal(name) then return true end
    local chosen = M.chosen() or {}
    return chosen[name] == true
end

-- The lid closed (true) or open (false), or nil for "as it was": turn the
-- screens wanted off off, or give back the ones no longer wanted off.
-- Never no screen: a screen is turned off only while another stays on,
-- and with none other left every screen comes back.
function M.settle(closed)
    if closed ~= nil then M.closed = closed end
    local screens = hl.get_monitors({ all = true }) or {}
    local other = false
    for _, s in ipairs(screens) do
        if s.enabled and not wanted_off(s.name) then other = true end
    end
    local back = false
    for name in pairs(off) do
        if not wanted_off(name) then back = true end
    end
    if other and not back then
        for _, s in ipairs(screens) do
            if s.enabled and wanted_off(s.name) then
                off[s.name] = true
                hl.monitor({ output = s.name, disabled = true })
            end
        end
    elseif next(off) ~= nil then
        off = {}
        hl.exec_cmd("hyprctl reload")
    end
end

-- Called by every read of the config that loads it. `wanted`, when given,
-- says whether the lid acts (the desktop's simurvan.monitors.lid);
-- `chosen`, when given, gives the screens the person turned off (the
-- desktop's simurvan.monitors.off). The login screen gives neither.
function M.watch(wanted, chosen)
    off = {}
    M.wanted = wanted or function() return true end
    M.chosen = chosen or function() return {} end
    _G.simurvan_lid = M.settle
    hl.bind("switch:on:Lid Switch", function() M.settle(true) end, { locked = true })
    hl.bind("switch:off:Lid Switch", function() M.settle(false) end, { locked = true })
    local function ask()
        -- A screen turned off in the panel needs no lid to be settled:
        -- at once, then again when logind answers.
        if next(M.chosen() or {}) ~= nil then M.settle(nil) end
        hl.exec_cmd(M.ask)
    end
    for _, event in ipairs({ "hyprland.start", "config.reloaded", "monitor.added", "monitor.removed" }) do
        hl.on(event, ask)
    end
end

return M
