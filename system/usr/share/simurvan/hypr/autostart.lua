-- Simurvan: what starts with the desktop (system layer).
-- The shell (rail, bar, panels) is Quickshell and shows notifications
-- itself (ADR 0194); mako is not started here: D-Bus starts it only when a
-- notification comes while the shell is not running, and the shell takes
-- the service back once mako shows nothing. hyprsunset is night light;
-- hypridle dims and locks.
--
-- hypridle is a user service (simurvan-hypridle.service, Restart=on-failure)
-- started the moment Hyprland is up, before the shell (audit UI-3): until
-- it listens, the idle lock and the lock before a sleep the system starts
-- (the lid) lock nothing. Hyprland's socket is handed to the user manager
-- first; a failed unit from an earlier session is cleared; at the end of
-- the session it is stopped. Lock and Sleep in the desktop start hyprlock
-- themselves (bin/lock).
-- The shell draws, so it starts with this machine's client environment
-- (simurvan.client, ADR 0036; client-env hands it to D-Bus too, for mako). shell-watch restarts the shell
-- once in software rendering when its rail and island are not on the
-- screen after 30 s, and says so; once on the screen, it starts the shell
-- again when it stops, a bounded number of times (ADR 0161). hardware-notice says, when drivers wait
-- for a network (ADR 0045), what is missing and how to connect; it ends at
-- once when nothing waits.
--
-- The shell first, the rest once the desktop is on the screen (ADR 0076):
-- in a session greetd started, the desktop starts behind the shell's cover
-- (ADR 0074), and every helper that starts with it (each a client that
-- connects, a polkit agent that starts Qt and wakes the portals) competes
-- with the shell's first frames for the CPU. They start when the cover's
-- layer closes, or after the cover's own limit when no cover comes (a
-- shell that does not start); at once outside such a session. Never twice
-- in a session: a reload reads this file again with the same _G (as
-- monitors.lua relies on), so the mark is kept there, not in a local that
-- every reload starts afresh (audit RX-UI-14).

local function helpers()
    if rawget(_G, "simurvan_helpers_started") then return end
    _G.simurvan_helpers_started = true
    hl.exec_cmd("hyprsunset")
    -- The polkit agent is the shell itself (ADR 0323); it starts
    -- hyprpolkitagent only when it cannot be the agent.
    hl.exec_cmd("/usr/share/simurvan/bin/hardware-notice")
    -- Whether a finger is set, asked of fprintd now and kept, so the lock
    -- screen reads a file and never waits on the reader (ADR 0379).
    hl.exec_cmd("/usr/share/simurvan/bin/lock-fingerprint refresh")
end

local after_cover = simurvan.handoff ~= nil and simurvan.handoff.pending()
if after_cover then
    hl.on("layer.closed", function(layer)
        if layer and layer.namespace == simurvan.handoff.cover then helpers() end
    end)
    hl.timer(helpers, { timeout = simurvan.handoff.limit_ms, type = "oneshot" })
end

hl.on("hyprland.start", function()
    hl.exec_cmd("systemctl --user import-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE; "
        .. "systemctl --user reset-failed simurvan-hypridle.service; "
        .. "systemctl --user restart simurvan-hypridle.service")
    hl.exec_cmd(simurvan.client .. "--shell qs -p /usr/share/simurvan/shell")
    hl.exec_cmd("/usr/share/simurvan/bin/shell-watch")
    if not after_cover then helpers() end
end)

hl.on("hyprland.shutdown", function()
    hl.exec_cmd("systemctl --user stop simurvan-hypridle.service")
end)
