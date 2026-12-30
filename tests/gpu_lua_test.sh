#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # literal $ in the Lua
# ADR 0242: what the GPU asks of the desktop. hypr/gpu.lua under Lua 5.4
# with a stand-in for Hyprland's hl, on made-up sysfs trees (each card's
# device/uevent, as the kernel writes it):
#  - VMware's SVGA (vmwgfx, or its PCI id 15ad:0405) and VirtualBox's
#    vboxvideo: Hyprland draws the cursor (no_hardware_cursors), on the
#    desktop and on the login screen;
#  - every card a driver Mesa has no 3D for (qxl, the firmware's
#    framebuffer), or a virtio GPU without virgl: no blur, no shadows, no
#    animations, set after the whole config (the theme turns shadows on
#    last), at Hyprland's start and after every reload;
#  - a GPU with 3D (i915, amdgpu, virtio with virgl, vmwgfx itself): none;
#  - simurvan.gpu.light = false in a file of the person's own: none;
#  - its list of drivers without 3D is machine.rs's NO_3D.
# Then the wiring: the desktop and the login screen read it.
#
#   tests/gpu_lua_test.sh      (needs lua5.4 or lua)
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SHARE=$ROOT/system/usr/share/simurvan
GPU=$SHARE/hypr/gpu.lua
LUA=$(command -v lua5.4 || command -v lua) || { echo "missing: lua5.4"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
is() { [[ $1 == "$2" ]] || { printf '  got:  %q\n  want: %q\n' "$1" "$2"; return 1; }; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# card ROOT N DRIVER PCI_ID [FEATURES]: a DRM card in a made-up sysfs.
card() {
    local d=$1/sys/class/drm/card$2/device
    mkdir -p "$d"
    printf 'DRIVER=%s\nPCI_CLASS=30000\nPCI_ID=%s\n' "$3" "$4" >"$d/uevent"
    if [[ -n ${5:-} ]]; then
        mkdir -p "$d/virtio1"
        printf '%s\n' "$5" >"$d/virtio1/features"
    fi
}

# desktop ROOT [LUA]: what the desktop's config leaves, as gpu.lua is
# used in simurvan.lua: apply_desktop, then the sections (LUA, a file of
# the person's own), then the theme (shadows on), then Hyprland's start
# and a reload. One line per value: "<key> <value>".
desktop() {
    cat >"$work/run.lua" <<EOF
local values, events = {}, {}
local function flatten(prefix, t)
    for k, v in pairs(t) do
        local key = prefix == "" and k or prefix .. "." .. k
        if type(v) == "table" then flatten(key, v) else values[key] = v end
    end
end
hl = {
    config = function(t) flatten("", t) end,
    on = function(event, fn) events[event] = events[event] or {}; table.insert(events[event], fn) end,
}
simurvan = {}
local gpu = dofile("$GPU")
gpu.apply_desktop(simurvan)
${2:-}
hl.config({ decoration = { shadow = { enabled = true } }, animations = { enabled = true } })
for _, fn in ipairs(events["hyprland.start"] or {}) do fn() end
local after_start = {}
for k, v in pairs(values) do after_start[k] = v end
-- A reload: the theme again, then config.reloaded.
hl.config({ decoration = { shadow = { enabled = true } }, animations = { enabled = true } })
for _, fn in ipairs(events["config.reloaded"] or {}) do fn() end
local keys = {}
for k in pairs(values) do keys[#keys + 1] = k end
table.sort(keys)
for _, k in ipairs(keys) do
    if after_start[k] ~= values[k] then print("CHANGED-BY-RELOAD " .. k) end
    print(k .. " " .. tostring(values[k]))
end
EOF
    SIMURVAN_ROOT=$1 "$LUA" "$work/run.lua" 2>&1
}

LIGHT=$'animations.enabled false\ncursor.no_hardware_cursors true\ndecoration.blur.enabled false\ndecoration.shadow.enabled false'
NONE=$'animations.enabled true\ndecoration.shadow.enabled true'

r=$work/vmware
card "$r" 0 vmwgfx 15AD:0405
check "VMware (vmwgfx, 3D on): Hyprland draws the cursor, the effects stay" \
    is "$(desktop "$r")" $'animations.enabled true\ncursor.no_hardware_cursors true\ndecoration.shadow.enabled true'
r=$work/vmware-id
card "$r" 0 "" 15ad:0405
check "VMware's SVGA by its PCI id alone: the cursor too" \
    is "$(desktop "$r" | grep cursor)" "cursor.no_hardware_cursors true"
r=$work/vbox
card "$r" 0 vboxvideo 80EE:BEEF
check "VirtualBox's vboxvideo (no 3D): the cursor, and no effects" \
    is "$(desktop "$r")" "$LIGHT"
r=$work/qxl
card "$r" 0 qxl 1B36:0100
check "QEMU's qxl (no 3D: llvmpipe): no blur, shadows or animations, after the theme and after a reload" \
    is "$(desktop "$r")" $'animations.enabled false\ndecoration.blur.enabled false\ndecoration.shadow.enabled false'
r=$work/simpledrm
card "$r" 0 simple-framebuffer ""
check "the firmware's framebuffer (nomodeset): no effects" \
    is "$(desktop "$r" | grep -c false)" 3
r=$work/virtio
card "$r" 0 virtio-pci 1AF4:1050 0000000000
check "virtio without virgl: no effects" is "$(desktop "$r" | grep -c false)" 3
r=$work/virgl
card "$r" 0 virtio-pci 1AF4:1050 1000000000
check "virtio with virgl: the effects stay" is "$(desktop "$r")" "$NONE"
r=$work/intel
card "$r" 0 i915 8086:9A49
check "a GPU with 3D (i915): nothing changes" is "$(desktop "$r")" "$NONE"
r=$work/hybrid
card "$r" 0 simple-framebuffer ""
card "$r" 1 amdgpu 1002:73BF
check "one card with 3D among others: not software" is "$(desktop "$r")" "$NONE"
r=$work/none
mkdir -p "$r"
check "no DRM card at all: nothing assumed" is "$(desktop "$r")" "$NONE"

# Hyprland's log is not read (it never names the renderer on the desktop).
check "Hyprland's log is not read for the renderer" bash -c '! grep -qE "hyprland\.log|Renderer:" "$1"' _ "$GPU"

check "simurvan.gpu.light = false in the person's own file keeps the effects" \
    is "$(desktop "$work/qxl" 'simurvan.gpu.light = false')" "$NONE"
check "and a cursor line of their own wins" \
    is "$(desktop "$work/vmware" 'hl.config({ cursor = { no_hardware_cursors = false } })' | grep cursor)" "cursor.no_hardware_cursors false"

# The login screen: its cursor only.
greeter() {
    cat >"$work/g.lua" <<EOF
hl = { config = function(t) for k, v in pairs(t) do for k2, v2 in pairs(v) do print(k .. "." .. k2 .. " " .. tostring(v2)) end end end,
       on = function() print("ERROR the login screen waits for no event here") end }
dofile("$GPU").apply_greeter()
EOF
    SIMURVAN_ROOT=$1 "$LUA" "$work/g.lua" 2>&1
}
check "the login screen on VMware: Hyprland draws the cursor" is "$(greeter "$work/vmware")" "cursor.no_hardware_cursors true"
check "the login screen on qxl: nothing (it has no effects)" is "$(greeter "$work/qxl")" ""

# The list of drivers without 3D is machine.rs's.
rust=$(sed -n '/^pub const NO_3D/,/^\];/p' "$ROOT/crates/simurvan-cli/src/machine.rs" | grep -o '"[^"]*"' | tr -d '"' | sort | tr '\n' ' ')
lua=$(sed -n '/^M.no_3d = {/,/^}/p' "$GPU" | grep -o '"[^"]*"' | tr -d '"' | sort | tr '\n' ' ')
check "gpu.lua's drivers without 3D are machine.rs's NO_3D ($lua)" is "$lua" "$rust"

# The wiring.
check "the desktop applies it before its sections" \
    grep -q 'require("/usr/share/simurvan/hypr/gpu").apply_desktop(simurvan)' "$SHARE/hypr/simurvan.lua"
check "... and before the layers load" bash -c '
    a=$(grep -n "hypr/gpu\").apply_desktop" "$1" | cut -d: -f1); b=$(grep -n "load_all()" "$1" | cut -d: -f1)
    [[ -n $a && -n $b && $a -lt $b ]]' _ "$SHARE/hypr/simurvan.lua"
check "the login screen applies its part" \
    grep -q 'require("/usr/share/simurvan/hypr/gpu").apply_greeter()' "$SHARE/greeter/hyprland.lua"

printf 'gpu.lua: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
