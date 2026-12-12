-- Simurvan: the three layers (ADR 0028 decision 2), the one loader every
-- section of the desktop goes through. Read-only, sealed by MANIFEST.sha256.
--
-- A section is read from three places, always in this order; a later
-- layer wins:
--
--   system   /usr/share/simurvan/hypr/<section>.lua   the package; sealed
--   machine  /etc/simurvan/<section>.lua              the installer, `simurvan
--                                                     machine detect`, the admin
--   user     ~/.config/simurvan/<section>.lua         you; never overwritten
--
-- A missing file is skipped without a word. A broken one is reported
-- (Hyprland shows its config error; plain Lua prints it) and the next
-- layer still loads: nothing in /etc or your home can take the desktop
-- down. SIMURVAN_ROOT is put in front of the system and machine paths
-- (tests only, as in Simurvan's shell scripts).

local M = {}

M.order = { "system", "machine", "user" }
M.sections = { "monitors", "env", "input", "look", "apps", "autostart", "rules", "keys" }

-- Machine files the installer writes under their own name, loaded at the
-- start of that section's machine layer: the keyboard chosen at install
-- (simurvan-installer, with KEYMAP in /etc/vconsole.conf).
M.machine_extra = { input = { "keyboard" } }

local function config_home()
    local x = os.getenv("XDG_CONFIG_HOME")
    if x and x ~= "" then return x end
    return (os.getenv("HOME") or "") .. "/.config"
end

local root = os.getenv("SIMURVAN_ROOT") or ""
M.dirs = {
    system = root .. "/usr/share/simurvan/hypr",
    machine = root .. "/etc/simurvan",
    user = config_home() .. "/simurvan",
}

-- What happened, in order: { section, layer, file, state } with state
-- "loaded", "missing" or "broken". Read by the tests.
M.log = {}

-- Load one file by its full path through require, so Hyprland watches it
-- and reloads when it is saved. The search path holds that one file and
-- the module name is unique, so no other module is shadowed or reused.
local function load_file(section, layer, file)
    local path = M.dirs[layer] .. "/" .. file .. ".lua"
    local name = "simurvan:" .. layer .. ":" .. file
    local saved = package.path
    package.path = path
    package.loaded[name] = nil
    -- Which layer is being read, for the files that need to know whose a
    -- line is (monitors.lua: the user's own screen rules win, audit UI-2).
    local shared = rawget(_G, "simurvan")
    if shared then shared.layer = layer end
    local ok, err = pcall(require, name)
    if shared then shared.layer = nil end
    package.path = saved
    local state = "loaded"
    if not ok then
        err = tostring(err)
        if err:find("module '" .. name .. "' not found", 1, true) then
            state = "missing"
        else
            state = "broken"
            print("simurvan: " .. path .. ": " .. err)
        end
    end
    M.log[#M.log + 1] = { section = section, layer = layer, file = file, state = state }
    if state == "missing" and layer == "system" then
        print("simurvan: " .. path .. " is missing (reinstall: sudo pacman -S simurvan)")
    end
    return state
end

-- ADR 0078: Alt+Shift switches layouts only where there are two or more,
-- so the defaults no longer carry the switch and the installer writes it
-- into keyboard.lua with the layouts. A keyboard.lua written before that
-- names two layouts and no options (it relied on the default's switch):
-- it keeps its switch. Read as text, never run again.
M.group_toggle = "grp:alt_shift_toggle"
function M.keyboard_switch(text)
    local layouts = text:match('kb_layout%s*=%s*"([^"]*)"')
    if layouts and layouts:find(",", 1, true) and not text:find("kb_options", 1, true) then
        return M.group_toggle
    end
    return nil
end
local function keyboard_compat(layer)
    local f = io.open(M.dirs[layer] .. "/keyboard.lua", "r")
    if not f then return end
    local text = f:read("a") or ""
    f:close()
    local switch = M.keyboard_switch(text)
    if switch and hl then
        hl.config({ input = { kb_options = switch } })
    end
end

-- One section, from the given layers (all three by default), in order.
function M.load(section, layers)
    for _, layer in ipairs(layers or M.order) do
        if layer == "machine" then
            for _, extra in ipairs(M.machine_extra[section] or {}) do
                if load_file(section, layer, extra) == "loaded" and extra == "keyboard" then
                    keyboard_compat(layer)
                end
            end
        end
        load_file(section, layer, section)
    end
end

-- Every section, in M.sections order.
function M.load_all()
    for _, section in ipairs(M.sections) do
        M.load(section)
    end
end

return M
