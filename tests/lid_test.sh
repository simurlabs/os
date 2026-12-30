#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # literal $ in the stand-ins and the Lua
# ADR 0160 (audit RX-UI-6): a laptop with its lid closed and another screen
# on. hypr/lid.lua under Lua 5.4 with a stand-in for Hyprland's hl (its
# screens, its rules, what it runs): closed with another screen on, the
# laptop's own panel is turned off, and only then; opened, or the other
# screen gone, it comes back by reading the config again; nothing of ours
# off, nothing read again; simurvan.monitors.lid = false does nothing at
# all. bin/lid-state with stand-ins for busctl and hyprctl: logind's
# LidClosed reaches lid.lua, and a logind with no answer changes nothing.
# Then the wiring: the desktop and the login screen both watch the lid,
# from the switch and on every start, read and screen change.
#
#   tests/lid_test.sh      (needs lua5.4 or lua)
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SHARE=$ROOT/system/usr/share/simurvan
LID=$SHARE/hypr/lid.lua
STATE=$SHARE/bin/lid-state
LUA=$(command -v lua5.4 || command -v lua) || { echo "missing: lua5.4"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# lid SCREENS STEPS: what lid.lua does. SCREENS is a Lua list of
# { name, enabled }; STEPS is Lua run after lid.watch() with `bind(chord)`
# (a switch event), `on(event)` (a Hyprland event), `seen(closed)` (what
# bin/lid-state's eval calls) and `reload()` (a config read: the rules
# eval added are gone, the screens back as the config gives them). Prints
# one line per thing Hyprland was asked: "OFF <output>", "RUN <cmd>".
lid() {
    cat >"$work/run.lua" <<EOF
local screens = $1
local binds, events = {}, {}
local function copy(t) local c = {} for i, s in ipairs(t) do c[i] = { name = s.name, enabled = s.enabled } end return c end
local given = copy(screens)
hl = {
    get_monitors = function(o)
        if not (o and o.all) then print("ERROR get_monitors without all") end
        return copy(screens)
    end,
    monitor = function(r)
        if r.disabled ~= true or r.mode or r.scale or r.position then print("ERROR rule " .. tostring(r.output)) end
        print("OFF " .. r.output)
        for _, s in ipairs(screens) do if s.name == r.output then s.enabled = false end end
    end,
    exec_cmd = function(c) print("RUN " .. c) end,
    bind = function(chord, fn, opts)
        if not (opts and opts.locked) then print("ERROR " .. chord .. " not on the lock screen") end
        binds[chord] = fn
    end,
    on = function(event, fn) events[event] = events[event] or {}; table.insert(events[event], fn) end,
}
simurvan = { monitors = { lid = true, off = {} } }
local lid = dofile("$LID")
local function watch() binds, events = {}, {}; lid.watch(function() return simurvan.monitors.lid end, function() return simurvan.monitors.off end) end
watch()
function bind(chord) binds[chord]() end
function on(event) for _, fn in ipairs(events[event] or {}) do fn() end end
function seen(closed) simurvan_lid(closed) end
function plug(name) table.insert(screens, { name = name, enabled = true }) end
function unplug(name) for i, s in ipairs(screens) do if s.name == name then table.remove(screens, i) return end end end
function reload() screens = copy(given); for _, s in ipairs(screens) do s.enabled = true end; watch() end
$2
EOF
    "$LUA" "$work/run.lua" 2>&1
}
DOCKED='{ { name = "eDP-1", enabled = true }, { name = "DP-1", enabled = true } }'
ALONE='{ { name = "eDP-1", enabled = true } }'
DESK='{ { name = "DP-1", enabled = true }, { name = "HDMI-A-1", enabled = true } }'
is() { [[ $1 == "$2" ]] || { printf '  got: %q\n  want: %q\n' "$1" "$2"; return 1; }; }

check "the lid closed with another screen on turns the laptop's panel off" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch")')" "OFF eDP-1"
check "... every laptop panel, never another screen" \
    is "$(lid '{ { name = "eDP-1", enabled = true }, { name = "DSI-1", enabled = true }, { name = "LVDS-1", enabled = true }, { name = "HDMI-A-1", enabled = true } }' 'bind("switch:on:Lid Switch")')" \
    $'OFF eDP-1\nOFF DSI-1\nOFF LVDS-1'
check "the lid closed with no other screen leaves the panel on (no screen at all is worse)" \
    is "$(lid "$ALONE" 'bind("switch:on:Lid Switch")')" ""
check "... nor does another screen that is off count" \
    is "$(lid '{ { name = "eDP-1", enabled = true }, { name = "DP-1", enabled = false } }' 'bind("switch:on:Lid Switch")')" ""
check "the lid opened gives the panel back by reading the config again" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch"); bind("switch:off:Lid Switch")')" $'OFF eDP-1\nRUN hyprctl reload'
check "... once: opened again, nothing of ours is off" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch"); bind("switch:off:Lid Switch"); bind("switch:off:Lid Switch")')" $'OFF eDP-1\nRUN hyprctl reload'
check "the lid opened with nothing of ours off reads nothing again" \
    is "$(lid "$DOCKED" 'bind("switch:off:Lid Switch")')" ""
check "a panel the config itself keeps off is never brought back" \
    is "$(lid '{ { name = "eDP-1", enabled = false }, { name = "DP-1", enabled = true } }' 'bind("switch:on:Lid Switch"); bind("switch:off:Lid Switch")')" ""
check "the other screen unplugged under a closed lid: the panel comes back" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch"); unplug("DP-1"); seen(true)')" $'OFF eDP-1\nRUN hyprctl reload'
check "the lid already closed when Hyprland starts: logind's word turns the panel off" \
    is "$(lid "$DOCKED" 'on("hyprland.start"); seen(true)')" $'RUN /usr/share/simurvan/bin/lid-state\nOFF eDP-1'
check "a config read with the lid still closed turns it off again (the read gave its rule back)" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch"); reload(); on("config.reloaded"); seen(true)')" \
    $'OFF eDP-1\nRUN /usr/share/simurvan/bin/lid-state\nOFF eDP-1'
check "... and after a read the lid opened reads nothing again: the read gave the panel back" \
    is "$(lid "$DOCKED" 'bind("switch:on:Lid Switch"); reload(); bind("switch:off:Lid Switch")')" "OFF eDP-1"
check "a screen plugged in under a closed lid: logind is asked and the panel goes off" \
    is "$(lid "$ALONE" 'bind("switch:on:Lid Switch"); plug("DP-1"); on("monitor.added"); seen(true)')" \
    $'RUN /usr/share/simurvan/bin/lid-state\nOFF eDP-1'
check "a screen that goes asks logind too" \
    is "$(lid "$ALONE" 'on("monitor.removed")')" "RUN /usr/share/simurvan/bin/lid-state"
check "no laptop panel (a desktop): the lid's word changes nothing" \
    is "$(lid "$DESK" 'seen(true); bind("switch:on:Lid Switch"); seen(false)')" ""
check "simurvan.monitors.lid = false: the panel stays on" \
    is "$(lid "$DOCKED" 'simurvan.monitors.lid = false; bind("switch:on:Lid Switch"); seen(true)')" ""
# ADR 0254: a screen turned off in the Display panel follows the same
# rule: off only while another screen is on, back when none is.
check "0254: a screen turned off in the panel goes off at the next read, with no lid at all" \
    is "$(lid "$DESK" 'simurvan.monitors.off["HDMI-A-1"] = true; on("config.reloaded")')" \
    $'OFF HDMI-A-1\nRUN /usr/share/simurvan/bin/lid-state'
check "0254: ... and when another screen comes" \
    is "$(lid '{ { name = "DP-1", enabled = true } }' 'simurvan.monitors.off["HDMI-A-1"] = true; plug("HDMI-A-1"); on("monitor.added")')" \
    $'OFF HDMI-A-1\nRUN /usr/share/simurvan/bin/lid-state'
check "0254: never all off: the only screen left comes back" \
    is "$(lid "$DESK" 'simurvan.monitors.off["HDMI-A-1"] = true; on("config.reloaded"); unplug("DP-1"); on("monitor.removed")')" \
    $'OFF HDMI-A-1\nRUN /usr/share/simurvan/bin/lid-state\nRUN hyprctl reload\nRUN /usr/share/simurvan/bin/lid-state'
check "0254: every screen marked off is no screen off: none goes" \
    is "$(lid "$DESK" 'simurvan.monitors.off["HDMI-A-1"] = true; simurvan.monitors.off["DP-1"] = true; on("config.reloaded")')" \
    "RUN /usr/share/simurvan/bin/lid-state"
check "0254: a docked laptop, lid closed, the external screen marked off: the panel stays on" \
    is "$(lid "$DOCKED" 'simurvan.monitors.off["DP-1"] = true; seen(true)')" ""
check "0254: the lid opened while a screen is off by choice reads the config again, then that screen goes off again" \
    is "$(lid '{ { name = "eDP-1", enabled = true }, { name = "DP-1", enabled = true }, { name = "HDMI-A-1", enabled = true } }' 'simurvan.monitors.off["HDMI-A-1"] = true; seen(true); bind("switch:off:Lid Switch"); reload(); simurvan.monitors.off["HDMI-A-1"] = true; on("config.reloaded")')" \
    $'OFF eDP-1\nOFF HDMI-A-1\nRUN hyprctl reload\nOFF HDMI-A-1\nRUN /usr/share/simurvan/bin/lid-state'
check "lid.lua and Screens.js name the laptop panels simurvan names" \
    bash -c 'grep -qF "[\"eDP\", \"LVDS\", \"DSI\"].iter().any(|p| output.starts_with(p))" "$1" &&
        grep -qxF "M.prefixes = { \"eDP\", \"LVDS\", \"DSI\" }" "$2" &&
        grep -qF "return /^(eDP|LVDS|DSI)/.test(String(name || \"\"));" "$3"' \
    _ "$ROOT/crates/simurvan-cli/src/machine.rs" "$LID" "$ROOT/shell/greeter/Screens.js"

# ---- bin/lid-state: logind's LidClosed, handed to lid.lua
bin=$work/bin
mkdir -p "$bin"
export WORK=$work
cat >"$bin/busctl" <<'S'
#!/usr/bin/env bash
echo "busctl $*" >>"$WORK/calls"
case ${LOGIND:-closed} in
    closed) echo "b true" ;;
    open) echo "b false" ;;
    odd) echo "s nonsense" ;;
    *) exit 1 ;;
esac
S
cat >"$bin/hyprctl" <<'S'
#!/usr/bin/env bash
echo "hyprctl $*" >>"$WORK/calls"
echo ok
S
chmod +x "$bin"/*
state() { # state LOGIND: what lid-state asked hyprctl, and its exit code
    rm -f -- "$work/calls"
    LOGIND=$1 PATH=$bin:$PATH bash "$STATE" >"$work/out" 2>&1
    local rc=$?
    grep '^hyprctl' "$work/calls" 2>/dev/null
    echo "rc=$rc"
}
check "lid-state asks logind's LidClosed" bash -c 'LOGIND=closed PATH="$1:$PATH" bash "$2" && grep -qxF "busctl --timeout=5 get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager LidClosed" "$3/calls"' _ "$bin" "$STATE" "$work"
check "... closed: lid.lua hears true" is "$(state closed)" $'hyprctl eval simurvan_lid(true)\nrc=0'
check "... open: lid.lua hears false" is "$(state open)" $'hyprctl eval simurvan_lid(false)\nrc=0'
check "... no answer from logind: nothing changes" is "$(state none)" "rc=0"
check "... an answer that is no lid's: nothing changes" is "$(state odd)" "rc=0"
check "... and it says nothing" bash -c '[[ ! -s $1 ]]' _ "$work/out"

# ---- the wiring: the desktop and the login screen watch the lid
check "the desktop watches the lid, outside a section, as simurvan.monitors.lid says, and the screens the panel turned off (ADR 0254)" \
    grep -qxF 'require("/usr/share/simurvan/hypr/lid").watch(function() return simurvan.monitors.lid end, function() return simurvan.monitors.off end)' "$SHARE/hypr/simurvan.lua"
check "... none turned off by default, at every read" grep -qxF 'simurvan.monitors.off = {}' "$SHARE/hypr/monitors.lua"
check "... on by default" grep -qxF 'simurvan.monitors.lid = true' "$SHARE/hypr/monitors.lua"
check "the login screen watches the lid" grep -qxF 'require("/usr/share/simurvan/hypr/lid").watch()' "$SHARE/greeter/hyprland.lua"

printf 'lid: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
