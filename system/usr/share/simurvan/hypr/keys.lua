-- Simurvan: every key (system layer). Grouped as in
-- /usr/share/doc/simurvan/KEYBINDINGS.md (SUPER+/ shows them, in the
-- shell's keys panel):
--   SUPER = go/open, SUPER+SHIFT = move/stronger, SUPER+CTRL = system.
--   SUPER+ALT is yours: Simurvan never binds it.
-- The keys the shell shows are in shell/services/Shortcuts.qml; a test
-- holds the two to each other (ADR 0187).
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

------------------------------------------------------------ Core
hl.bind(key("Return"), app(apps.terminal))
hl.bind(key("Space"), shell("launcher", simurvan.client .. apps.launcher))
hl.bind(key("E"), app(apps.files))
hl.bind(key("B"), open(apps.browser))
hl.bind(key("N"), app(apps.editor))
hl.bind(key("slash"), run(panel .. " toggle keys"))
hl.bind(key("Q"), hl.dsp.window.close())

------------------------------------------------------------ Projects
hl.bind(key("P"), run(panel .. " projects"))

------------------------------------------------------------ Window management
local dirs = { H = "left", J = "down", K = "up", L = "right",
               left = "left", down = "down", up = "up", right = "right" }
for k, dir in pairs(dirs) do
    hl.bind(key(k), hl.dsp.focus({ direction = dir }))
    hl.bind(key("SHIFT + " .. k), hl.dsp.window.move({ direction = dir }))
end
hl.bind(key("F"), hl.dsp.window.fullscreen({ action = "toggle" }))
hl.bind(key("T"), hl.dsp.window.float({ action = "toggle" }))
hl.bind(key("Tab"), hl.dsp.focus({ last = true }))
hl.bind(key("mouse:272"), hl.dsp.window.drag(), { mouse = true })
hl.bind(key("mouse:273"), hl.dsp.window.resize(), { mouse = true })

------------------------------------------------------------ Workspaces
for i = 1, 9 do
    hl.bind(key(tostring(i)), hl.dsp.focus({ workspace = i }))
    hl.bind(key("SHIFT + " .. i), hl.dsp.window.move({ workspace = i }))
end

------------------------------------------------------------ Tools
hl.bind(key("X"), run(panel .. " barmode"))
hl.bind(key("M"), run(panel .. " focus"))
hl.bind(key("SHIFT + S"), run('grim -g "$(slurp)" - | wl-copy'))

------------------------------------------------------------ System
hl.bind(key("CTRL + W"), run(panel .. " toggle wifi"))
hl.bind(key("CTRL + B"), run(panel .. " toggle bluetooth"))
hl.bind(key("CTRL + A"), run(panel .. " toggle sound"))
hl.bind(key("CTRL + D"), run(panel .. " toggle display"))
hl.bind(key("CTRL + P"), run(panel .. " toggle battery"))
hl.bind(key("CTRL + C"), run(panel .. " toggle calendar"))
hl.bind(key("CTRL + Escape"), run(panel .. " toggle power"))
hl.bind(key("CTRL + N"), run(panel .. " toggle project"))
hl.bind(key("CTRL + K"), run(panel .. " toggle keyboard"))
hl.bind(key("CTRL + U"), run(panel .. " toggle media"))
hl.bind(key("CTRL + I"), run(panel .. " toggle notifications"))
-- hyprlock itself, never only a lock request through logind (audit UI-3:
-- with no hypridle listening, that request locks nothing). It works on the
-- lock screen too (ADR 0157): when the lock screen died and left the
-- session locked, it starts a new one; while one runs it does nothing.
hl.bind(key("CTRL + L"), run("/usr/share/simurvan/bin/lock"), { locked = true })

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
