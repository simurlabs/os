-- Simurvan: gaps, borders, the compositor's behaviour, animations and the
-- shell's surfaces (system layer).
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
        -- ADR 0273: a square 2 px border is hard to catch; the grab reaches
        -- 8 px outside it, and the pointer shows it can resize there.
        extend_border_grab_area = 8,
        hover_icon_on_border = true,
        -- ADR 0273: no tearing; async page flips fail on Intel i915 with
        -- fullscreen VRR and freeze a fullscreen game.
        allow_tearing = false,
    },
    decoration = {
        active_opacity = 1.0,
        inactive_opacity = 1.0,
        -- No blur and every window whole unless Appearance's Glass is on
        -- (ADR 0371): its block in ~/.config/simurvan/look.lua turns them
        -- on where the GPU draws (`simurvan appearance set --glass on`).
        blur = { enabled = false },
        -- ADR 0273: no window casts a shadow (the theme file says the same).
        shadow = { enabled = false },
    },
    -- ADR 0135 (audit UI-6): none with appearance.reduced_motion (bin/session).
    animations = { enabled = os.getenv("SIMURVAN_REDUCED_MOTION") ~= "1" },
    -- ADR 0273: a new window always opens right of, or below, the focused
    -- one, never by where the pointer happens to be.
    dwindle = { preserve_split = true, force_split = 2 },
    -- ADR 0273: the scratch workspace hides when the workspace changes.
    binds = { hide_special_on_workspace_change = true },
    cursor = {
        -- ADR 0273: the pointer gets out of the way while typing.
        hide_on_key_press = true,
        -- ADR 0273: the cursor theme comes from XCURSOR_THEME (env.lua);
        -- pushing it into GSettings at start wakes gvfsd and dconf over
        -- D-Bus before the first frame, for nothing.
        sync_gsettings_theme = false,
    },
    xwayland = {
        -- ADR 0280: an X11 app draws at the screen's own pixels instead of
        -- being stretched by a fractional scale (1.25 on a 15.6" 1080p
        -- laptop), which left its text blurry. Wayland apps are untouched.
        force_zero_scaling = true,
    },
    render = {
        -- ADR 0273: an HDR screen stays in SDR when a window goes
        -- fullscreen; switching by itself washed out SDR content.
        cm_auto_hdr = 0,
    },
    misc = {
        disable_splash_rendering = true,
        mouse_move_enables_dpms = true,
        key_press_enables_dpms = true,
        focus_on_activate = true,
        -- ADR 0273: the Display panel says the scale; no notice of
        -- Hyprland's own on top.
        disable_scale_notification = true,
        -- ADR 0273: no VRR; fullscreen VRR blanked some Intel and AMD
        -- screens on every fullscreen toggle.
        vrr = 0,
        -- ADR 0273: "not responding" only after three missed pings, not
        -- for one busy moment of an app.
        anr_missed_pings = 3,
        -- ADR 0157 (audit RX-UI-1): a lock screen that died (a crash, the
        -- OOM killer) leaves the session locked; a new hyprlock may take
        -- it over (SUPER+CTRL+L works while locked, the idle lock again).
        -- Off, Hyprland refused every new one and only a TTY got back in.
        allow_session_lock_restore = true,
    },
})

-- Simurvan's motion (ADR 0241): its own curves and timings, quick and calm,
-- in place of the compositor's stock set. Speed is in tenths of a second.
-- Things arrive on a glide (fast, then a long soft landing, no overshoot),
-- leave on a fold (a gentle start, then away), and a workspace drifts in
-- from a short way off rather than sliding a whole screen. Nothing takes
-- longer than 260 ms; leaving is always quicker than arriving.
-- With appearance.reduced_motion (SIMURVAN_REDUCED_MOTION=1, above) or on
-- a machine that draws in software (gpu.lua) none of it runs.
hl.curve("simurvan-glide", { type = "bezier", points = { { 0.16, 1.0 }, { 0.3, 1.0 } } })
hl.curve("simurvan-fold", { type = "bezier", points = { { 0.4, 0.0 }, { 0.9, 0.6 } } })
hl.curve("simurvan-drift", { type = "bezier", points = { { 0.25, 0.8 }, { 0.25, 1.0 } } })
hl.curve("simurvan-even", { type = "bezier", points = { { 0.45, 0.0 }, { 0.55, 1.0 } } })

-- Everything not named below (popups, the screen waking, a screen added)
-- glides too, never at the stock 800 ms.
hl.animation({ leaf = "global", enabled = true, speed = 2.2, bezier = "simurvan-glide" })
hl.animation({ leaf = "fade", enabled = true, speed = 1.8, bezier = "simurvan-glide" })
-- A window comes in from 94 % of its size, leaves to 96 %, moves on a glide.
hl.animation({ leaf = "windowsIn", enabled = true, speed = 2.2, bezier = "simurvan-glide", style = "popin 94%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.4, bezier = "simurvan-fold", style = "popin 96%" })
hl.animation({ leaf = "windowsMove", enabled = true, speed = 2.0, bezier = "simurvan-glide" })
-- Fades: in a little slower than out; focus and dimming even.
hl.animation({ leaf = "fadeIn", enabled = true, speed = 1.8, bezier = "simurvan-glide" })
hl.animation({ leaf = "fadeOut", enabled = true, speed = 1.2, bezier = "simurvan-fold" })
hl.animation({ leaf = "fadeSwitch", enabled = true, speed = 2.0, bezier = "simurvan-even" })
hl.animation({ leaf = "fadeShadow", enabled = true, speed = 2.0, bezier = "simurvan-even" })
hl.animation({ leaf = "fadeDim", enabled = true, speed = 2.4, bezier = "simurvan-even" })
hl.animation({ leaf = "fadeLayersIn", enabled = true, speed = 1.6, bezier = "simurvan-glide" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.0, bezier = "simurvan-fold" })
-- Layers (menus, panels, notifications of apps): a fade only; the shell's
-- own panels move themselves, and its bar, rail and cover never move
-- (the layer rules below).
hl.animation({ leaf = "layersIn", enabled = true, speed = 1.6, bezier = "simurvan-glide", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.0, bezier = "simurvan-fold", style = "fade" })
-- Workspaces drift in from 12 % of the screen away, fading; the special
-- workspace from below.
hl.animation({ leaf = "workspaces", enabled = true, speed = 2.6, bezier = "simurvan-drift", style = "slidefade 12%" })
hl.animation({ leaf = "specialWorkspace", enabled = true, speed = 2.2, bezier = "simurvan-drift", style = "slidefadevert 20%" })
-- The border's colour follows focus evenly; it never spins.
hl.animation({ leaf = "border", enabled = true, speed = 2.4, bezier = "simurvan-even" })
hl.animation({ leaf = "borderangle", enabled = false })

-- The shell's own surfaces: the island and rail never pop in.
hl.layer_rule({ name = "simurvan-island", match = { namespace = "^simurvan-island$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-rail", match = { namespace = "^simurvan-rail$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-wallpaper", match = { namespace = "^simurvan-wallpaper$" }, no_anim = true })
-- The menu opens at once (ADR 0345): no fade of its layer either.
hl.layer_rule({ name = "simurvan-menu", match = { namespace = "^simurvan-menu$" }, no_anim = true })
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
