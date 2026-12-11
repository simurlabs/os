-- Simurvan: what starts with the desktop (system layer).
-- The shell (rail, island, panels) is Quickshell; mako shows
-- notifications; hyprsunset is night light; hypridle dims and locks.
-- The shell and mako draw, so they start with this machine's client
-- environment (simurvan.client, ADR 0036). shell-watch restarts the shell
-- once in software rendering when its rail and island are not on the
-- screen after 30 s, and says so. hardware-notice says, when drivers wait
-- for a network (ADR 0045), what is missing and how to connect; it ends at
-- once when nothing waits.
--
-- The shell first, the rest once the desktop is on the screen (ADR 0076):
-- in a session greetd started, the desktop starts behind the shell's cover
-- (ADR 0074), and every helper that starts with it (each a client that
-- connects, a polkit agent that starts Qt and wakes the portals) competes
-- with the shell's first frames for the CPU. They start when the cover's
-- layer closes, or after the cover's own limit when no cover comes (a
-- shell that does not start); at once outside such a session, and after a
-- reload of the config they are not started twice.

local helpers_started = false
local function helpers()
    if helpers_started then return end
    helpers_started = true
    hl.exec_cmd(simurvan.client .. "mako")
    hl.exec_cmd("hyprsunset")
    hl.exec_cmd("systemctl --user start hyprpolkitagent")
    hl.exec_cmd("/usr/share/simurvan/bin/hardware-notice")
end

local after_cover = simurvan.handoff ~= nil and simurvan.handoff.pending()
if after_cover then
    hl.on("layer.closed", function(layer)
        if layer and layer.namespace == simurvan.handoff.cover then helpers() end
    end)
    hl.timer(helpers, { timeout = simurvan.handoff.limit_ms, type = "oneshot" })
end

hl.on("hyprland.start", function()
    hl.exec_cmd(simurvan.client .. "qs -p /usr/share/simurvan/shell")
    hl.exec_cmd("/usr/share/simurvan/bin/shell-watch")
    -- MEASUREMENT ONLY (audit UI-3 proposal, not for merge): hypridle with
    -- the shell, before the handoff, to measure enter-to-desktop.
    hl.exec_cmd("hypridle -c /usr/share/simurvan/hypr/hypridle.conf")
    if not after_cover then helpers() end
end)
