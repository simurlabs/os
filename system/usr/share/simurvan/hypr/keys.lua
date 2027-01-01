-- Simurvan: every key (system layer). Grouped as in
-- /usr/share/doc/simurvan/KEYBINDINGS.md (SUPER+/ shows them, in the
-- shell's keys panel):
--   SUPER = go/open, SUPER+SHIFT = move/stronger, SUPER+CTRL = system.
--   SUPER+ALT is yours: Simurvan never binds it.
-- Every key that does one thing is in /usr/share/simurvan/actions.json
-- (ADR 0196), the same list the Simurvan menu, the Keys panel and the key
-- chips read, so a key shown is always the key bound (SUPER+CTRL+Space,
-- the wallpaper changer, is shell:wallpapers there, ADR 0405). Only the
-- keys bound in loops (focus, move, workspaces, the mouse, hardware keys)
-- are here,
-- and actions.json names each of them once as a family.
-- Your keys go in ~/.config/simurvan/keys.lua (hl.unbind first to take
-- over one of these).

local SUPER = "SUPER"
local panel = "qs -p /usr/share/simurvan/shell ipc call shell"
local apps = simurvan.apps

local function key(chord) return SUPER .. " + " .. chord end
local function run(cmd) return hl.dsp.exec_cmd(cmd) end
-- The shell when it runs, else this fallback (ADR 0188): a key never does
-- nothing because the shell is restarting.
local function shell(call, fallback)
    return run(panel .. " " .. call .. " || " .. fallback)
end
-- Apps start with this machine's client environment (simurvan.client,
-- ADR 0036). open-app tells you when the app is not installed yet
-- (Chromium arrives on the first boot with internet).
local function app(cmd) return run(simurvan.client .. cmd) end
local function open(cmd) return app("/usr/share/simurvan/bin/open-app " .. cmd) end
-- The terminal starts in the folder of the window in front, and Files
-- opens on it (simurvan here, ADR 0219): the folder Files shows, or the
-- one the terminal's shell is in; anything else is the home folder.
local function here(cmd) return app("simurvan here -- " .. cmd) end
local function show(cmd) return app("simurvan here --show -- " .. cmd) end

------------------------------------------------------------ Actions
local hlact = {
    close = function() return hl.dsp.window.close() end,
    fullscreen = function() return hl.dsp.window.fullscreen({ action = "toggle" }) end,
    float = function() return hl.dsp.window.float({ action = "toggle" }) end,
    last = function() return hl.dsp.focus({ last = true }) end,
    -- Window layouts (ADR 0370), the module simurvan.lua loads.
    layouts = function() return simurvan.layout.keys("next") end,
    layoutsback = function() return simurvan.layout.keys("back") end,
    narrower = function() return simurvan.layout.keys("narrower") end,
    wider = function() return simurvan.layout.keys("wider") end,
}
-- What one action's `do` does, as a dispatcher.
local function dispatch(a)
    local kind, arg = a["do"]:match("^(%a+):(.*)$")
    if kind == "shell" then
        if a.fallback then return shell(arg, simurvan.client .. apps[a.fallback]) end
        return run(panel .. " " .. arg)
    elseif kind == "app" then return app(apps[arg])
    elseif kind == "open" then return open(apps[arg])
    elseif kind == "here" then return here(apps[arg])
    elseif kind == "show" then return show(apps[arg])
    elseif kind == "hl" and hlact[arg] then return hlact[arg]()
    elseif kind == "exec" then return run(arg)
    end
    return nil
end
-- SUPER+CTRL+L runs hyprlock itself (bin/lock), never only a lock request
-- through logind (audit UI-3), and works on the lock screen too (ADR
-- 0157): actions marked locked are bound with { locked = true }.
local root = os.getenv("SIMURVAN_ROOT") or ""
-- Read with loadfile: while a section loads, require searches only that
-- section's own file (layers.lua).
local json_chunk, why = loadfile(root .. "/usr/share/simurvan/hypr/json.lua")
local actions
if json_chunk then actions, why = json_chunk().read(root .. "/usr/share/simurvan/actions.json") end
if not actions then
    -- Never a desktop without keys: the terminal, the menu and close.
    print("simurvan: keys: " .. tostring(why) .. "; binding the core keys only")
    actions = { actions = {
        { bind = "Return", ["do"] = "here:terminal" },
        { bind = "Space", ["do"] = "shell:launcher", fallback = "launcher" },
        { bind = "Q", ["do"] = "hl:close" },
    } }
end
-- The Keys panel runs an action with Enter (ADR 0229) through the very
-- dispatcher its key is bound to: hyprctl dispatch 'simurvan.action("id")'.
local bound = {}
simurvan.action = function(id) return bound[id] end
for _, a in ipairs(actions.actions) do
    if a.bind and a["do"] then
        local d = dispatch(a)
        if d then
            if a.id then bound[a.id] = d end
            hl.bind(key(a.bind), d, a.locked and { locked = true } or nil)
        else
            print("simurvan: keys: " .. a.id .. " does not say what it does")
        end
    end
end

------------------------------------------------------------ Window management
local dirs = { H = "left", J = "down", K = "up", L = "right",
               left = "left", down = "down", up = "up", right = "right" }
for k, dir in pairs(dirs) do
    hl.bind(key(k), hl.dsp.focus({ direction = dir }))
    hl.bind(key("SHIFT + " .. k), hl.dsp.window.move({ direction = dir }))
end
hl.bind(key("mouse:272"), hl.dsp.window.drag(), { mouse = true })
hl.bind(key("mouse:273"), hl.dsp.window.resize(), { mouse = true })

------------------------------------------------------------ Workspaces
for i = 1, 9 do
    hl.bind(key(tostring(i)), hl.dsp.focus({ workspace = i }))
    hl.bind(key("SHIFT + " .. i), hl.dsp.window.move({ workspace = i }))
end

------------------------------------------------------------ Hardware keys
-- Hardware keys work on the lock screen too.
local hw = { locked = true, repeating = true }
hl.bind("XF86AudioRaiseVolume", run("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"), hw)
hl.bind("XF86AudioLowerVolume", run("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"), hw)
hl.bind("XF86AudioMute", run("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
hl.bind("XF86AudioMicMute", run("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true })
-- Brightness goes through simurvan so the keys, the shell and idle dimming
-- all change the same backlight device, never below 5%.
hl.bind("XF86MonBrightnessUp", run("simurvan brightness +5"), hw)
hl.bind("XF86MonBrightnessDown", run("simurvan brightness -5"), hw)
hl.bind("XF86AudioPlay", run("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPause", run("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioNext", run("playerctl next"), { locked = true })
hl.bind("XF86AudioPrev", run("playerctl previous"), { locked = true })
