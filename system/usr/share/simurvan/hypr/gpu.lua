-- Simurvan: what this machine's GPU asks of the desktop (ADR 0242), for
-- the desktop (simurvan.lua) and the login screen (greeter/hyprland.lua).
-- Read when the config is read, at every session start; nothing is
-- written anywhere.
--
-- 1. The cursor. On a virtual GPU whose hardware cursor plane the
--    compositor cannot rely on (VMware's SVGA, vmwgfx, PCI 15ad:0405;
--    VirtualBox's vboxvideo), Hyprland draws the cursor itself
--    (cursor.no_hardware_cursors). The machine layer
--    (/etc/simurvan/env.lua, `simurvan machine detect`) has said the same
--    on vmwgfx since ADR 0036; the same value twice, never a conflict.
--    This does not rely on that file having been written, or kept.
-- 2. Software rendering. When Hyprland itself draws with Mesa's llvmpipe
--    (on the CPU), blur, shadows and animations cost every frame there:
--    the desktop turns them off (`light`). It is known by the cards: every
--    DRM card's kernel driver is one Mesa has no 3D driver for, or a
--    virtio GPU without virgl (the rule `simurvan machine detect` uses:
--    crates/simurvan-cli/src/machine.rs NO_3D, which a test holds equal
--    to the list below). Hyprland's own word for its renderer is not
--    read: Hyprland 0.57.2 stops its log file once the config is read
--    (debug:disable_logs is on by default) and creates its renderer after
--    that (Compositor.cpp, STAGE_PRIORITY then STAGE_BASICINIT), so the
--    desktop's log never names it. A GPU with a 3D driver whose 3D is off
--    (VMware's SVGA with 3D acceleration off) is not seen as software.
--
-- Set simurvan.gpu.light = false (look section, your own file) to keep the
-- effects anyway; your own cursor line wins over this one too.
--
-- The sysfs it reads is under SIMURVAN_ROOT (tests only).

local M = {}

-- Kernel display drivers Mesa has no 3D driver for (machine.rs NO_3D).
M.no_3d = {
    "ast", "bochs-drm", "cirrus", "cirrus-qemu", "gud", "hyperv_drm",
    "mgag200", "qxl", "simple-framebuffer", "udl", "vboxvideo",
}
-- Virtual GPUs whose hardware cursor the compositor cannot use well.
M.cursor_drivers = { "vmwgfx", "vboxvideo" }
M.cursor_pci = { "15AD:0405" } -- VMware SVGA II
-- How many DRM cards are looked at (card0 ... card15).
M.max_cards = 16

local root = os.getenv("SIMURVAN_ROOT") or ""

local function read(path)
    local f = io.open(root .. path, "r")
    if not f then return nil end
    local t = f:read("a")
    f:close()
    return t
end

local function has(list, v)
    for _, x in ipairs(list) do
        if x == v then return true end
    end
    return false
end

-- Bit 0 of a virtio device's features (VIRTIO_GPU_F_VIRGL) is its 3D.
local function virgl(dev)
    local f = read(dev .. "/features")
    if f and f:match("^%s*1") then return true end
    for i = 0, 31 do
        f = read(dev .. "/virtio" .. i .. "/features")
        if f and f:match("^%s*1") then return true end
    end
    return false
end

-- The DRM cards, from each card's device uevent: { card, driver, pci }.
function M.cards()
    local out = {}
    for n = 0, M.max_cards - 1 do
        local dev = "/sys/class/drm/card" .. n .. "/device"
        local ue = read(dev .. "/uevent")
        if ue then
            local driver = ue:match("DRIVER=([^\n]+)") or ""
            local pci = (ue:match("PCI_ID=([^\n]+)") or ""):upper()
            local soft = has(M.no_3d, driver)
            if driver == "virtio-pci" or driver == "virtio_gpu" then
                soft = not virgl(dev)
            end
            out[#out + 1] = { card = "card" .. n, driver = driver, pci = pci, software = soft }
        end
    end
    return out
end

-- Whether the compositor should draw the cursor itself.
function M.software_cursor(cards)
    for _, c in ipairs(cards or M.cards()) do
        if has(M.cursor_drivers, c.driver) or has(M.cursor_pci, c.pci) then return true end
    end
    return false
end

-- Whether every card draws in software (none at all: unknown, not software).
function M.software_cards(cards)
    cards = cards or M.cards()
    if #cards == 0 then return false end
    for _, c in ipairs(cards) do
        if not c.software then return false end
    end
    return true
end

-- The effects a CPU-drawn desktop goes without.
M.light_config = {
    decoration = { blur = { enabled = false }, shadow = { enabled = false } },
    animations = { enabled = false },
}

-- The desktop: the cursor now, so a user's own line read later wins; the
-- light mode after the whole config (the theme, read last, turns shadows
-- on), at Hyprland's start and after every reload.
function M.apply_desktop(shared)
    local cards = M.cards()
    if M.software_cursor(cards) then
        hl.config({ cursor = { no_hardware_cursors = true } })
    end
    shared.gpu = M
    M.light = nil -- simurvan.gpu.light = false in a user file keeps the effects
    local function settle()
        if M.light == false then return end
        if M.software_cards(cards) then hl.config(M.light_config) end
    end
    hl.on("hyprland.start", settle)
    hl.on("config.reloaded", settle)
end

-- The login screen: its cursor only (it has no effects of its own).
function M.apply_greeter()
    if M.software_cursor() then
        hl.config({ cursor = { no_hardware_cursors = true } })
    end
end

return M
