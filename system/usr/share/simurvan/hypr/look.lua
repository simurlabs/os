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
    animations = { enabled = true },
    dwindle = { preserve_split = true },
    misc = {
        disable_splash_rendering = true,
        mouse_move_enables_dpms = true,
        key_press_enables_dpms = true,
        focus_on_activate = true,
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
