-- Simurvan: window rules (system layer).

-- Apps cannot maximize themselves over the tiling layout.
hl.window_rule({
    name = "simurvan-no-maximize",
    match = { class = ".*" },
    suppress_event = "maximize",
})

-- XWayland's invisible helper windows never take the focus (drag and drop).
hl.window_rule({
    name = "simurvan-xwayland-drags",
    match = { class = "^$", title = "^$", xwayland = true, float = true, fullscreen = false, pin = false },
    no_focus = true,
})

-- File choosers float above the work, centred and never larger than the
-- screen: the chooser asks for its last size, which can be taller than a
-- small screen, and then opens with its title above the top edge.
hl.window_rule({
    name = "simurvan-dialogs",
    match = { class = "^xdg-desktop-portal-gtk$" },
    float = true,
    center = true,
    max_size = { "monitor_w*0.9", "monitor_h*0.9" },
})
