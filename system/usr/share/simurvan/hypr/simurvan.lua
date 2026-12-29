-- Simurvan: the system part of the Hyprland config (Hyprland 0.57+, Lua).
--
-- Read-only (root, 0644) and checked by `simurvan doctor`. Do not copy it:
-- your ~/.config/hypr/hyprland.lua requires it, then your theme colors,
-- then ~/.config/hypr/user.lua.
--
-- The desktop is one file per section, each read from three layers
-- (system, then /etc/simurvan, then ~/.config/simurvan; a later one wins):
--
--   monitors   mode, position and scale for every screen
--   env        environment for apps; GPU fallbacks
--   input      keyboard, mouse, touchpad
--   look       gaps, borders, animations, the shell's surfaces
--   apps       terminal, launcher, files, browser, editor
--   autostart  what starts with the desktop
--   rules      window rules
--   keys       every key (KEYBINDINGS.md)
--
-- To change something, open ~/.config/simurvan/<section>.lua.

-- Shared between the sections (and your files): simurvan.apps,
-- simurvan.monitors, and simurvan.client: put in front of a command, it
-- runs that app with this machine's client environment (ADR 0036; for
-- example software rendering on VMware's GPU), which Hyprland itself must
-- not have.
simurvan = { apps = {}, monitors = {}, client = "/usr/share/simurvan/bin/client-env " }

-- The GPU (ADR 0242): the cursor drawn by Hyprland on a virtual GPU whose
-- hardware cursor lags; no blur, shadows or animations where Hyprland draws
-- in software. Before the sections, so a file of yours can say otherwise
-- (simurvan.gpu.light = false; your own cursor line).
require("/usr/share/simurvan/hypr/gpu").apply_desktop(simurvan)

-- Window layouts (ADR 0370): every workspace's pick put back on every
-- read, the switch (SUPER+Y), narrower and wider (SUPER+[ and SUPER+]).
-- Before the sections, so the keys section binds the module's keys and a
-- file of yours can call simurvan.layout.set.
simurvan.layout = require("/usr/share/simurvan/hypr/layouts")
simurvan.layout.load()

require("/usr/share/simurvan/hypr/layers").load_all()

-- The lid (ADR 0160): closed with another screen on, the laptop's own
-- panel is off; simurvan.monitors.lid = false (monitors section) keeps it
-- on. A screen turned off in the Display panel (simurvan.monitors.off,
-- ADR 0254) is off on the same rule. Not in a section: a section's require finds only its own file.
require("/usr/share/simurvan/hypr/lid").watch(function() return simurvan.monitors.lid end, function() return simurvan.monitors.off end)
