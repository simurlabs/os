-- Simurvan: keyboard, mouse and touchpad (system layer).
--
-- The keyboard chosen at install (/etc/simurvan/keyboard.lua, machine
-- layer) replaces the layout below: US English alone until then, with no
-- Alt+Shift switch, as there is nothing to switch to (ADR 0078).

hl.config({
    input = {
        kb_layout = "us",
        follow_mouse = 1,
        repeat_rate = 35,
        repeat_delay = 250,
        touchpad = {
            natural_scroll = true,
            tap_to_click = true,
        },
    },
})
