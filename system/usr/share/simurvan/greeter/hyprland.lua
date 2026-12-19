-- Simurvan: the compositor of the login screen (ADR 0014). Read-only,
-- checked by `simurvan doctor`. It shows the greeter and nothing else:
-- no keys (only the lid's switch, ADR 0160), no animations of its own, no
-- splash. When the greeter quits
-- (after a login, or because it failed) Hyprland exits with it; a greeter
-- that failed leaves its exit code in $SIMURVAN_GREETER_STATE/failed, and
-- /usr/share/simurvan/bin/greeter falls back to the text login.
--
-- Of the three layers (ADR 0028) the login screen reads the machine's:
-- /etc/simurvan/env.lua (GPU fallbacks for Hyprland, such as the cursor on
-- VMware) and the keyboard chosen at install; client.env is the greeter's. It has no user layer: no
-- one is logged in yet.

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

hl.env("XCURSOR_THEME", "Adwaita")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")

hl.config({
    general = { gaps_in = 0, gaps_out = 0, border_size = 0 },
    decoration = { blur = { enabled = false } },
    animations = { enabled = false },
    input = {
        -- US English alone until the keyboard chosen at install (the
        -- machine layer, below) says otherwise (ADR 0078).
        kb_layout = "us",
        repeat_rate = 35,
        repeat_delay = 250,
    },
    misc = {
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        force_default_wallpaper = 0,
        -- The boot screen's night (ADR 0040; Zafaran night, ADR 0070), the
        -- colour the console was given for colour 0 on the kernel's command
        -- line: what is on the screen before the greeter's first frame is
        -- the night the boot screen left, never black. The greeter rises
        -- out of it.
        background_color = "rgb(1a1d24)",
        -- The greeter's Hyprland runs under /usr/share/simurvan/bin/greeter, which
        -- handles its exit itself (text login on failure) instead of
        -- start-hyprland restarting it; no banner about that on the login.
        disable_watchdog_warning = true,
    },
    -- Hyprland's own words to its stdout (the journal, and the log the
    -- greeter reads for a display cause, ADR 0052). Hyprland stops them
    -- once this config is read unless both are set (debug:disable_logs and
    -- debug:enable_stdout_logs, Logger.cpp of 0.57.2): its assertion that
    -- the GPU has no OpenGL ES 3.0 comes after, and was lost (gles2 probe,
    -- ISO E2E run 47585379790).
    debug = { disable_logs = false, enable_stdout_logs = true },
})

-- The cursor on a virtual GPU whose hardware cursor lags (ADR 0242).
require("/usr/share/simurvan/hypr/gpu").apply_greeter()

local layers = require("/usr/share/simurvan/hypr/layers")
layers.load("monitors", { "machine" })
layers.load("env", { "machine" })
layers.load("input", { "machine" })

-- The lid (ADR 0160): closed with another screen on, the laptop's own
-- panel is off and the login screen is on the other screen, as on the
-- desktop.
require("/usr/share/simurvan/hypr/lid").watch()

-- The greeter, through client-env: what this machine's clients need (ADR
-- 0036: software rendering on VMware's GPU, or after a start that drew
-- nothing), for the greeter only, never for this Hyprland. Its output,
-- Wayland errors included, goes to the journal (simurvan-greeter-qs).
-- The instance is written down first: /usr/share/simurvan/bin/greeter
-- asks this Hyprland whether the greeter's layer is on the screen.
-- `hyprctl dispatch` takes a Lua dispatcher since Hyprland 0.55: the
-- plain word `exit` is an error there, and Hyprland would stay up after
-- the greeter ended (a black screen, no text login).
-- After a login (ADR 0074) the greeter itself asks this Hyprland to exit,
-- its window still on the screen, and writes `launched` first: Quickshell
-- then ends with its compositor, which is no failure.
hl.on("hyprland.start", function()
    hl.exec_cmd("sh -c 'echo \"$HYPRLAND_INSTANCE_SIGNATURE\" > \"$SIMURVAN_GREETER_STATE/instance\"; "
        .. "systemd-cat -t simurvan-greeter-qs -- /usr/share/simurvan/bin/client-env "
        .. "qs -p /usr/share/simurvan/shell/greeter.qml; rc=$?; "
        .. "[ \"$rc\" = 0 ] || [ -e \"$SIMURVAN_GREETER_STATE/launched\" ] || echo \"$rc\" > \"$SIMURVAN_GREETER_STATE/failed\"; "
        .. "hyprctl dispatch \"hl.dsp.exit()\"'")
end)
