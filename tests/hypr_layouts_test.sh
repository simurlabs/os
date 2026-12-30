#!/usr/bin/env bash
# simurvan:lane arch
# Window layouts (ADR 0370), hypr/layouts.lua under Lua 5.4 with a stand-in
# for Hyprland's hl:
#  - every saved pick is put back on every read of the config (a
#    `hyprctl reload` drops the rules `hyprctl eval` added), by the bare
#    workspace id, never a `name:` selector (broken in 0.57);
#  - a name it does not know is Tile;
#  - a workspace made with no pick gets its screen's layout once (wide
#    Scroll, tall Main with the main window on top, else Tile) and asks
#    `simurvan layouts adopt` to keep it; the user's layer may say other;
#  - Float floats only the tiled windows it found, marks them, and leaving
#    Float tiles only those again;
#  - one window on a wide screen is 16:9, never boxed on a tall or square
#    screen;
#  - dialogs and pickers float centred within 90 %, the picture-in-picture
#    window is pinned;
#  - SUPER+Y: the switch lights the next layout, Y steps, SUPER let go (or
#    Enter) applies through `simurvan layouts set`, Esc cancels, the shell
#    hears every step; SUPER+[ and SUPER+] do the right thing per layout.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SHARE=$ROOT/system/usr/share/simurvan
MOD=$SHARE/hypr/layouts.lua
LUA=$(command -v lua5.4 || command -v lua) || { echo "missing: lua5.4"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
has() { grep -qxF -- "$2" <<<"$1" || { printf '  missing line: %s\n  in:\n%s\n' "$2" "$1" | head -40; return 1; }; }
lacks() { ! grep -qF -- "$2" <<<"$1" || { printf '  unwanted: %s\n' "$2"; return 1; }; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/root/usr/share/simurvan/hypr" "$work/root/usr/share/simurvan/shell/settings" "$work/root/etc/simurvan" \
    "$work/home/.config/simurvan" "$work/home/.local/state/simurvan"
cp "$SHARE/hypr/json.lua" "$work/root/usr/share/simurvan/hypr/"
[[ -f $SHARE/hypr/dialogs.lua ]] && cp "$SHARE/hypr/dialogs.lua" "$work/root/usr/share/simurvan/hypr/"
[[ -f $ROOT/shell/settings/layouts.json ]] && cp "$ROOT/shell/settings/layouts.json" "$work/root/usr/share/simurvan/shell/settings/"

# run STATE USER MONITORS STEPS: load layouts.lua with the saved picks
# STATE (JSON or ""), the user's layer USER (JSON or ""), the screens
# MONITORS (a Lua list) and the active workspace's windows, then STEPS
# (Lua). Prints one line per thing Hyprland was asked.
run() {
    if [[ -n $1 ]]; then printf '%s' "$1" >"$work/home/.local/state/simurvan/layouts.json"; else rm -f "$work/home/.local/state/simurvan/layouts.json"; fi
    if [[ -n $2 ]]; then printf '%s' "$2" >"$work/home/.config/simurvan/layouts.json"; else rm -f "$work/home/.config/simurvan/layouts.json"; fi
    cat >"$work/run.lua" <<EOF
local monitors = $3
local windows = {}
local events, binds, timers = {}, {}, {}
local function repr(v)
    if type(v) ~= "table" then return tostring(v) end
    if v.address then return v.address end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local out = {}
    for _, k in ipairs(keys) do
        local val = v[k]
        if val == nil then val = v[tonumber(k)] end
        out[#out + 1] = k .. "=" .. repr(val)
    end
    return "{" .. table.concat(out, ",") .. "}"
end
local function dsp(kind) return function(a) return { __dsp = kind, arg = a } end end
hl = {
    workspace_rule = function(t) print("WSRULE " .. repr(t)) return {} end,
    window_rule = function(t) print("WRULE " .. repr(t)) return {} end,
    config = function(t) print("CONFIG " .. repr(t)) end,
    exec_cmd = function(c) print("RUN " .. c) end,
    on = function(e, fn) events[e] = events[e] or {}; table.insert(events[e], fn) end,
    bind = function(chord, fn, opts) binds[chord] = fn end,
    define_submap = function(name, a, b) local fn = b or a; fn() end,
    timer = function(fn, opts) local t = { fn = fn, opts = opts, on = true }
        function t:set_enabled(v) self.on = v end
        function t:is_enabled() return self.on end
        timers[#timers + 1] = t
        return t end,
    get_monitors = function() return monitors end,
    get_active_monitor = function() return monitors[1] end,
    get_active_workspace = function() return { id = ACTIVE or 1, monitor = monitors[1], special = false } end,
    get_workspace = function(id) return { id = tonumber(id), monitor = monitors[1], special = false } end,
    get_workspace_windows = function(id) return windows end,
    get_workspaces = function() return WORKSPACES or {} end,
    is_key_down = function(k) return DOWN and DOWN[k] or false end,
    dispatch = function(d)
        if type(d) == "function" then d() return true end
        print("DISPATCH " .. d.__dsp .. " " .. repr(d.arg))
        return true
    end,
    dsp = {
        submap = dsp("submap"), event = dsp("event"), layout = dsp("layout"), no_op = dsp("no_op"),
        window = { float = dsp("float"), tag = dsp("tag"), resize = dsp("resize") },
    },
}
simurvan = {}
local layouts = dofile("$MOD")
simurvan.layout = layouts
layouts.load()
function on(e, arg) for _, fn in ipairs(events[e] or {}) do fn(arg) end end
function key(chord) assert(binds[chord], "no bind " .. chord)() end
function tick() for _, t in ipairs(timers) do if t.on then t.fn() end end end
function reload() events, binds, timers = {}, {}, {}; layouts = dofile("$MOD"); simurvan.layout = layouts; layouts.load() end
function wins(list) windows = list end
print("--")
$4
EOF
    HOME=$work/home XDG_CONFIG_HOME="" XDG_STATE_HOME="" SIMURVAN_ROOT=$work/root "$LUA" "$work/run.lua" 2>&1
    # CodeRabbit on #429: a Lua run that fails fails the suite, so a
    # traceback never passes a check that something is absent.
    local rc=$?
    if ((rc != 0)); then
        printf 'LUA FAILED (exit %s)\n' "$rc"
        printf '%s\n' "${4:0:120}" >>"$work/lua-failures"
    fi
}
LAPTOP='{ { name = "eDP-1", width = 1920, height = 1080, transform = 0, scale = 1.25 } }'
WIDE='{ { name = "DP-1", width = 3440, height = 1440, transform = 0, scale = 1 } }'
TALL='{ { name = "DP-2", width = 1080, height = 1920, transform = 0, scale = 1 } }'
TURNED='{ { name = "DP-3", width = 1920, height = 1080, transform = 1, scale = 1 } }'
DESK='{ { name = "DP-1", width = 3440, height = 1440, transform = 0, scale = 1 }, { name = "eDP-1", width = 2560, height = 1600, transform = 0, scale = 1.6 } }'
MIXED='{ { name = "DP-1", width = 3440, height = 1440, transform = 0, scale = 1 }, { name = "DP-2", width = 1080, height = 1920, transform = 0, scale = 1 } }'

[[ -f $MOD ]] || { echo "FAIL hypr/layouts.lua is missing"; echo "hypr layouts: 0 passed, 1 failed"; exit 1; }

# ---- persistence: every saved pick, again on every read
out=$(run '{"version": 1, "workspaces": {"1": "scroll", "2": "main", "4": "float", "6": "stack"}}' '' "$LAPTOP" 'reload()')
check "a saved Scroll is put back on its workspace by its bare id" has "$out" 'WSRULE {layout=scrolling,workspace=1}'
check "a saved Main is put back" has "$out" 'WSRULE {layout=master,workspace=2}'
check "a saved Stack is put back" has "$out" 'WSRULE {layout=monocle,workspace=6}'
check "a saved Float tiles nothing underneath and floats its windows by a rule" has "$out" 'WSRULE {layout=dwindle,workspace=4}'
check "... the Float rule names the workspace by its bare id" has "$out" 'WRULE {enabled=true,float=true,match={workspace=4},name=simurvan-layout-float-4}'
check "every pick again after a reload (twice in all)" test "$(grep -c '^WSRULE {layout=scrolling,workspace=1}$' <<<"$out")" -eq 2
check "never the name: selector" lacks "$out" 'workspace=name:'
out=$(run '{"version": 1, "workspaces": {"3": "spiral", "5": 7}}' '' "$LAPTOP" '')
check "a name it does not know is Tile" has "$out" 'WSRULE {layout=dwindle,workspace=3}'
check "... so is a value that is not a name" has "$out" 'WSRULE {layout=dwindle,workspace=5}'
out=$(run 'not json {' '' "$LAPTOP" '')
check "a broken state file is skipped, the desktop still loads" has "$out" '--'
check "... with no rule from it" lacks "$out" 'WSRULE'

# ---- a new workspace: its screen's layout, once
out=$(run '' '' "$WIDE" 'on("workspace.created_early", { id = 5, special = false, monitor = { width = 3440, height = 1440, transform = 0 } })')
check "wide screen: Scroll for a new workspace" has "$out" 'WSRULE {layout=scrolling,workspace=5}'
check "... kept by simurvan layouts adopt" has "$out" 'RUN simurvan layouts adopt 5 scroll'
out=$(run '' '' "$TALL" 'on("workspace.created_early", { id = 2, special = false, monitor = { width = 1080, height = 1920, transform = 0 } })')
check "tall screen: Main, the main window on top" has "$out" 'WSRULE {layout=master,layout_opts={orientation=top},workspace=2}'
check "... kept" has "$out" 'RUN simurvan layouts adopt 2 main'
out=$(run '' '' "$TURNED" 'on("workspace.created_early", { id = 2, special = false, monitor = { width = 1920, height = 1080, transform = 1 } })')
check "a screen turned on its side is tall" has "$out" 'RUN simurvan layouts adopt 2 main'
out=$(run '' '' "$LAPTOP" 'on("workspace.created_early", { id = 7, special = false, monitor = { width = 1920, height = 1080, transform = 0 } })')
check "any other screen: Tile" has "$out" 'WSRULE {layout=dwindle,workspace=7}'
check "... kept too, so it never changes under you" has "$out" 'RUN simurvan layouts adopt 7 tile'
out=$(run '{"version": 1, "workspaces": {"5": "stack"}}' '' "$WIDE" 'on("workspace.created_early", { id = 5, special = false, monitor = { width = 3440, height = 1440, transform = 0 } })')
check "a workspace with a pick keeps it on a wide screen" lacks "$out" 'adopt'
check "... and its pick is the rule" lacks "$out" 'layout=scrolling'
# Graphite on #429: at start the workspace is not there yet, so its pick
# was put back without its screen's shape; when it is made, on a tall
# screen, a saved Main gets its main window on top again (never adopted).
out=$(run '{"version": 1, "workspaces": {"2": "main"}}' '' "$LAPTOP" 'on("workspace.created_early", { id = 2, special = false, monitor = { width = 1080, height = 1920, transform = 0 } })')
check "a saved Main made on a tall screen gets the main window on top again" has "$(sed -n '/^--$/,$p' <<<"$out")" 'WSRULE {layout=master,layout_opts={orientation=top},workspace=2}'
check "... its pick kept, not adopted" lacks "$out" 'adopt'
out=$(run '' '{"wide": "tile"}' "$WIDE" 'on("workspace.created_early", { id = 5, special = false, monitor = { width = 3440, height = 1440, transform = 0 } })')
check "the user's layer says wide screens Tile" has "$out" 'RUN simurvan layouts adopt 5 tile'
out=$(run '' '{"wide": "spiral"}' "$WIDE" 'on("workspace.created_early", { id = 5, special = false, monitor = { width = 3440, height = 1440, transform = 0 } })')
check "a screen layout it does not know is Tile" has "$out" 'RUN simurvan layouts adopt 5 tile'
out=$(run '' '' "$WIDE" 'on("workspace.created_early", { id = -98, special = true, name = "special:scratch" })')
check "the scratch workspace is left alone" lacks "$out" 'adopt'
out=$(run '' '' "$WIDE" 'WORKSPACES = { { id = 1, special = false, monitor = { width = 3440, height = 1440, transform = 0 } } }; on("config.reloaded")')
check "a workspace already there with no pick, after a reload: its screen's layout" has "$out" 'RUN simurvan layouts adopt 1 scroll'

# ---- Float: only what it floated comes back
out=$(run '' '' "$LAPTOP" 'wins({ { address = "0xa", floating = false, tags = "" }, { address = "0xb", floating = true, tags = "" } })
simurvan_layout_set("3", "float")
print("== leave")
wins({ { address = "0xa", floating = true, tags = "simurvan-float" }, { address = "0xb", floating = true, tags = "" }, { address = "0xc", floating = true, tags = { "simurvan-float" } } })
simurvan_layout_set("3", "tile")')
float_part=${out%%== leave*}
leave_part=${out#*== leave}
check "Float floats a tiled window" has "$float_part" 'DISPATCH float {action=enable,window=0xa}'
check "... and marks it as floated by Float" has "$float_part" 'DISPATCH tag {tag=+simurvan-float,window=0xa}'
check "... never a window already floating" lacks "$float_part" 'window=0xb'
check "leaving Float tiles what Float floated" has "$leave_part" 'DISPATCH float {action=disable,window=0xa}'
check "... a mark in a list of tags too" has "$leave_part" 'DISPATCH float {action=disable,window=0xc}'
check "... and takes its mark off" has "$leave_part" 'DISPATCH tag {tag=-simurvan-float,window=0xa}'
check "... never one you floated yourself" lacks "$leave_part" 'window=0xb'
check "... and the Float rule is off" has "$leave_part" 'WRULE {enabled=false,float=true,match={workspace=3},name=simurvan-layout-float-3}'
out=$(run '{"version": 1, "workspaces": {"3": "float"}}' '' "$LAPTOP" 'on("window.open", { address = "0xd", floating = true, tags = "", class = "foot", title = "~", workspace = { id = 3 } })
on("window.open", { address = "0xe", floating = true, tags = "", class = "xdg-desktop-portal-gtk", title = "Open File", workspace = { id = 3 } })
on("window.open", { address = "0xf", floating = false, tags = "", class = "foot", title = "~", workspace = { id = 1 } })')
check "a window opened on a Float workspace is marked as floated by Float" has "$out" 'DISPATCH tag {tag=+simurvan-float,window=0xd}'
check "... a dialog is not (it stays floating after)" lacks "$out" 'window=0xe'
check "... nor a window on another workspace" lacks "$out" 'window=0xf'
out=$(run '' '' "$LAPTOP" 'simurvan_layout_set("3", "spiral")')
check "set with a name it does not know is Tile" has "$out" 'WSRULE {layout=dwindle,workspace=3}'

# ---- one window on a wide screen, and the dialogs
out=$(run '' '' "$DESK" '')
check "one window on a wide screen: 16:9, the others untouched" has "$out" 'CONFIG {layout={single_window_aspect_ratio={1=16,2=9},single_window_aspect_ratio_tolerance=0.08}}'
out=$(run '' '' "$MIXED" '')
check "never with a tall screen beside it (it would box the window there)" has "$out" 'CONFIG {layout={single_window_aspect_ratio={1=0,2=0},single_window_aspect_ratio_tolerance=0.08}}'
out=$(run '' '{"single": "full"}' "$DESK" '')
check "Full width: off" has "$out" 'CONFIG {layout={single_window_aspect_ratio={1=0,2=0},single_window_aspect_ratio_tolerance=0.08}}'
out=$(run '' '' "$DESK" 'on("monitor.added", { name = "DP-2" })')
check "a screen plugged in looks again" test "$(grep -c '^CONFIG {layout=' <<<"$out")" -ge 2
out=$(run '' '' "$LAPTOP" '')
check "dialogs float, centred, within 90 %" grep -qE '^WRULE \{center=true,enabled=true,float=true,match=\{class=\^\(xdg-desktop-portal-gtk\|.*zenity.*\)\$\},max_size=\{1=monitor_w\*0\.9,2=monitor_h\*0\.9\},name=simurvan-dialog-classes\}$' <<<"$out"
check "... a class's dots are escaped" grep -qF 'org\.gnome\.Zenity' <<<"$out"
check "pickers by their title too" grep -qE '^WRULE \{center=true,enabled=true,float=true,match=\{title=\^\(Open File\|.*\)\$\},max_size=\{1=monitor_w\*0\.9,2=monitor_h\*0\.9\},name=simurvan-dialog-titles\}$' <<<"$out"
check "picture in picture floats, pinned, kept in shape" grep -qE '^WRULE \{.*float=true,keep_aspect_ratio=true,match=\{title=\^\(Picture-in-Picture\|.*\)\$\},.*name=simurvan-pip,pin=true.*\}$' <<<"$out"
out=$(run '' '{"dialogs": false}' "$LAPTOP" '')
check "Dialogs float off: the rules are off" grep -qE '^WRULE \{center=true,enabled=false,float=true,.*name=simurvan-dialog-classes\}$' <<<"$out"

# ---- SUPER+Y, the switch
out=$(run '{"version": 1, "workspaces": {"3": "tile"}}' '' "$LAPTOP" 'ACTIVE = 3; DOWN = { Super_L = true }
layouts.keys("next")()
print("== step")
key("SUPER + Y")
print("== let go")
DOWN = {}; tick()')
open_part=${out%%== step*}
step_part=${out#*== step}; step_part=${step_part%%== let go*}
go_part=${out#*== let go}
check "SUPER+Y opens the switch's keys" has "$open_part" 'DISPATCH submap simurvan-layouts'
check "... the shell hears it open, on this workspace, the next layout lit" has "$open_part" 'DISPATCH event simurvan-layouts open 3 tile main'
check "Y again lights the next one" has "$step_part" 'DISPATCH event simurvan-layouts lit scroll'
check "letting go of SUPER applies it through simurvan layouts set" has "$go_part" 'RUN simurvan layouts set --workspace 3 scroll'
check "... the keys are given back" has "$go_part" 'DISPATCH submap reset'
check "... the shell hears it close" has "$go_part" 'DISPATCH event simurvan-layouts close'
out=$(run '{"version": 1, "workspaces": {"3": "tile"}}' '' "$LAPTOP" 'ACTIVE = 3; DOWN = { Super_L = true }
layouts.keys("back")()')
check "SUPER+SHIFT+Y lights the one before (round: Float)" has "$out" 'DISPATCH event simurvan-layouts open 3 tile float'
out=$(run '{"version": 1, "workspaces": {"3": "main"}}' '' "$LAPTOP" 'ACTIVE = 3; DOWN = { Super_L = true }
layouts.keys("next")(); key("Escape"); DOWN = {}; tick()')
check "Esc cancels: nothing set" lacks "$out" 'layouts set'
check "... the keys given back" has "$out" 'DISPATCH submap reset'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; DOWN = { Super_L = true }
layouts.keys("next")(); key("SUPER + SHIFT + Y"); key("Return")')
check "with no pick the workspace is Tile; Enter applies the one lit" has "$out" 'RUN simurvan layouts set --workspace 2 tile'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.from_bar(); tick(); tick()')
check "opened from the bar, the switch waits for a choice (no SUPER held)" lacks "$out" 'layouts set'
check "... and is open" has "$out" 'DISPATCH event simurvan-layouts open 2 tile main'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.from_bar(); layouts.choose("stack")')
check "a click on a layout applies it" has "$out" 'RUN simurvan layouts set --workspace 2 stack'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.from_bar(); layouts.choose("spiral")')
check "a click on a name it does not know sets nothing" lacks "$out" 'layouts set'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.choose("main")')
check "a click with the switch closed sets nothing" lacks "$out" 'layouts set'
check "the switch's keys: Y, arrows, Enter, Esc and anything else cancels" \
    bash -c "grep -qF 'hl.bind(\"catchall\"' '$MOD' && grep -qF '\"SUPER + Y\"' '$MOD' && grep -qF '\"SUPER + SHIFT + Y\"' '$MOD' && grep -qF '\"Escape\"' '$MOD' && grep -qF '\"Return\"' '$MOD'"

# ---- narrower and wider, one pair for every layout
nw() { run "{\"version\": 1, \"workspaces\": {\"1\": \"$1\"}}" '' "$LAPTOP" "ACTIVE = 1; layouts.keys(\"$2\")()"; }
check "Main: the main window's share" has "$(nw main narrower)" 'DISPATCH layout mfact -0.05'
check "Main: wider" has "$(nw main wider)" 'DISPATCH layout mfact +0.05'
check "Scroll: the column's width steps" has "$(nw scroll narrower)" 'DISPATCH layout colresize -conf'
check "Scroll: wider" has "$(nw scroll wider)" 'DISPATCH layout colresize +conf'
check "Stack: the window before" has "$(nw stack narrower)" 'DISPATCH layout cycleprev'
check "Stack: the window after" has "$(nw stack wider)" 'DISPATCH layout cyclenext'
check "Tile: the window 5 % of the screen narrower" has "$(nw tile narrower)" 'DISPATCH resize {relative=true,x=-77,y=0}'
check "Tile: wider" has "$(nw tile wider)" 'DISPATCH resize {relative=true,x=77,y=0}'
check "Float: the window narrower too" has "$(nw float narrower)" 'DISPATCH resize {relative=true,x=-77,y=0}'

# CodeRabbit on #429: Lua errors are failures. The harness itself is
# checked: a run that raises is counted.
out=$(run '' '' "$LAPTOP" 'error("on purpose")')
check "the harness sees a Lua run that fails" has "$out" 'LUA FAILED (exit 1)'
if [[ -s $work/lua-failures ]]; then
    n=$(wc -l <"$work/lua-failures")
    n=$((n - 1)) # the one on purpose above
    if ((n > 0)); then
        FAIL=$((FAIL + n))
        printf 'FAIL %s Lua run(s) exited non-zero:\n' "$n"
        grep -vF 'error("on purpose")' "$work/lua-failures"
    fi
fi

# CodeRabbit on #429: Hyprland 0.57 hands its objects to Lua as userdata;
# every check of a workspace, monitor or window takes a table or userdata.
# shellcheck disable=SC2016  # $1 is bash -c's own argument
check "no object from Hyprland is checked to be a table only" bash -c '! grep -qE "type\((ws|mon|w)\) [~=]= \"table\"" "$1" && grep -qF "local function obj(v)" "$1"' _ "$MOD"

# CodeRabbit on #429: the bar's glyph opens the switch for its own screen's
# workspace, not the focused one.
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.from_bar("5")')
check "the bar opens the switch for the workspace it names" has "$out" 'DISPATCH event simurvan-layouts open 5 tile main'
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; layouts.from_bar("x")')
check "... a name that is not a workspace number opens nothing" lacks "$out" 'open'

# CodeRabbit on #429: what the pointer lights is what letting go applies.
out=$(run '' '' "$LAPTOP" 'ACTIVE = 2; DOWN = { Super_L = true }; layouts.keys("next")(); layouts.light("float"); DOWN = {}; tick()')
check "the pointer lights a layout and Lua is told" has "$out" 'DISPATCH event simurvan-layouts lit float'
check "... letting go of SUPER applies the one the pointer lit" has "$out" 'RUN simurvan layouts set --workspace 2 float'
out=$(run '' '' "$LAPTOP" 'layouts.light("float")')
check "... and with the switch closed it does nothing" lacks "$out" 'lit'

# CodeRabbit on #429: choosing Float again on a Float workspace floats
# the windows tiled since (SUPER+T), and leaves the floating ones alone.
out=$(run '{"version": 1, "workspaces": {"4": "float"}}' '' "$LAPTOP" 'wins({ { address = "0xa", floating = false, tags = "" }, { address = "0xb", floating = true, tags = "" } }); layouts.set("4", "float")')
check "Float again floats a window tiled since" has "$out" 'DISPATCH float {action=enable,window=0xa}'
check "... and leaves a floating one alone" lacks "$out" 'window=0xb'

echo "hypr layouts: $PASS passed, $FAIL failed"
((FAIL == 0))
