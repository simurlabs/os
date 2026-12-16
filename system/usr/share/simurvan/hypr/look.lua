-- Simurvan: gaps, animations and the shell's surfaces (system layer).
--
-- Colors, borders and rounding come from the theme file
-- (~/.config/hypr/simurvan-theme.lua, `simurvan theme render hyprland`),
-- loaded after every section.

hl.config({
    general = {
        gaps_in = 6,
        gaps_out = 14,
        layout = "dwindle",
        resize_on_border = true,
    },
    decoration = {
        active_opacity = 1.0,
        inactive_opacity = 1.0,
        blur = { enabled = false },
    },
    -- ADR 0135 (audit UI-6): none with appearance.reduced_motion (bin/session).
    animations = { enabled = os.getenv("SIMURVAN_REDUCED_MOTION") ~= "1" },
    dwindle = { preserve_split = true },
    misc = {
        disable_splash_rendering = true,
        mouse_move_enables_dpms = true,
        key_press_enables_dpms = true,
        focus_on_activate = true,
        -- ADR 0157 (audit RX-UI-1): a lock screen that died (a crash, the
        -- OOM killer) leaves the session locked; a new hyprlock may take
        -- it over (SUPER+CTRL+L works while locked, the idle lock again).
        -- Off, Hyprland refused every new one and only a TTY got back in.
        allow_session_lock_restore = true,
    },
})

-- One calm curve, 160 ms or less everywhere.
hl.curve("calm", { type = "bezier", points = { { 0.2, 0.0 }, { 0.0, 1.0 } } })
hl.animation({ leaf = "windows", enabled = true, speed = 2, bezier = "calm", style = "popin 92%" })
hl.animation({ leaf = "fade", enabled = true, speed = 2, bezier = "calm" })
hl.animation({ leaf = "layers", enabled = true, speed = 2, bezier = "calm", style = "fade" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 2, bezier = "calm", style = "slidefade 8%" })

-- The shell's own surfaces: the island and rail never pop in.
hl.layer_rule({ name = "simurvan-island", match = { namespace = "^simurvan-island$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-rail", match = { namespace = "^simurvan-rail$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-wallpaper", match = { namespace = "^simurvan-wallpaper$" }, no_anim = true })
-- The desktop's cover (ADR 0074) carries the login screen's picture on from
-- its first frame and fades by itself: Hyprland never fades it in or out.
hl.layer_rule({ name = "simurvan-cover", match = { namespace = "^simurvan-cover$" }, no_anim = true })

-- No cursor before the desktop (ADR 0074, amended 2026-12-09): in a session
-- greetd started (bin/session sets SIMURVAN_HANDOFF=1), until the shell's
-- cover has gone, the screen is the login screen's picture carried on, and
-- a cursor on it (Hyprland's own before any surface is under the pointer)
-- was a picture of its own (ISO E2E dual-boot run 48300568058). Hidden from
-- Hyprland's first frame (Simurvan's Hyprland, cursor-first-frame.patch),
-- shown again when the cover's layer closes, or after 10 s when no cover
-- ever comes (a shell that does not start: the cover gives up at 8 s).
-- Once a session: the cover leaves $XDG_RUNTIME_DIR/simurvan-handoff-done,
-- so a config reload later never hides the cursor again; when no cover
-- ever wrote it, the handoff's end is kept in _G, which a reload keeps
-- (audit RX-UI-14), so a reload neither hides the cursor for another 10 s
-- nor arms the helpers again (autostart.lua). Never looked for
-- in /tmp, where any local user could make it (audit UI-10): with no
-- runtime directory the handoff counts as done, as the cover counts it.
simurvan.handoff = { cover = "simurvan-cover", limit_ms = 10000 }
function simurvan.handoff.pending()
    if os.getenv("SIMURVAN_HANDOFF") ~= "1" then return false end
    if rawget(_G, "simurvan_handoff_over") then return false end
    local run = os.getenv("XDG_RUNTIME_DIR")
    if not run or run == "" then return false end
    local done = io.open(run .. "/simurvan-handoff-done", "r")
    if done then
        done:close()
        return false
    end
    return true
end
-- ADR 0181: bin/session asks this Hyprland to keep the login screen's last
-- frame until the cover's layer is mapped (SIMURVAN_ADOPT_FRAME, read by
-- Simurvan's Hyprland at its first modeset and first frame, after this
-- file). Once the handoff is over no cover comes again: a Hyprland started
-- again in this session (start-hyprland, after a crash) would wait 5 s for
-- it, so the request is cleared.
if not simurvan.handoff.pending() and (os.getenv("SIMURVAN_ADOPT_FRAME") or "") ~= "" then
    hl.env("SIMURVAN_ADOPT_FRAME", "")
end
if simurvan.handoff.pending() then
    hl.config({ cursor = { invisible = true } })
    local shown = false
    local function show()
        if shown then return end
        shown = true
        _G.simurvan_handoff_over = true
        hl.config({ cursor = { invisible = false } })
    end
    hl.on("layer.closed", function(layer)
        if layer and layer.namespace == simurvan.handoff.cover then show() end
    end)
    hl.timer(show, { timeout = simurvan.handoff.limit_ms, type = "oneshot" })
end
