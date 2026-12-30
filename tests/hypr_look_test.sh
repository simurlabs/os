#!/usr/bin/env bash
# simurvan:lane arch
# The compositor's look and behaviour (ADR 0273), read from the files: no
# window casts a shadow (look.lua and every theme's Hyprland file, whose
# Rust test renders each built-in theme), and the settings that keep the
# desktop calm and quick on every machine. tests/hypr_lua_check.py holds
# every key to Hyprland 0.57.2's own list.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOOK=$ROOT/system/usr/share/simurvan/hypr/look.lua
RENDER=$ROOT/crates/simurvan-theme/src/render.rs
PASS=0 FAIL=0
check() { # check <name> <fixed string> <file>
    if grep -qF -- "$2" "$3"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi
}
lacks() { # lacks <name> <fixed string> <file>
    if grep -qF -- "$2" "$3"; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; else PASS=$((PASS + 1)); fi
}

check "look.lua: no window shadow" 'shadow = { enabled = false },' "$LOOK"
check "theme file: no window shadow" 'shadow = {{ enabled = false }},' "$RENDER"
lacks "theme file: no shadow range, power or colour" 'render_power = ' "$RENDER"
check "theme file: every built-in theme rendered without one" 'fn no_window_casts_a_shadow()' "$RENDER"
check "no tearing" 'allow_tearing = false,' "$LOOK"
check "no VRR" 'vrr = 0,' "$LOOK"
check "a border is easy to grab" 'extend_border_grab_area = 8,' "$LOOK"
check "the pointer says a border resizes" 'hover_icon_on_border = true,' "$LOOK"
check "a new window opens right or below" 'dwindle = { preserve_split = true, force_split = 2 },' "$LOOK"
check "the scratch workspace hides on a workspace change" 'binds = { hide_special_on_workspace_change = true },' "$LOOK"
check "the pointer hides while typing" 'hide_on_key_press = true,' "$LOOK"
check "no GSettings sync at start" 'sync_gsettings_theme = false,' "$LOOK"
check "HDR screens stay in SDR for fullscreen" 'cm_auto_hdr = 0,' "$LOOK"
check "no scale notice of Hyprland's own" 'disable_scale_notification = true,' "$LOOK"
check "not responding after three missed pings" 'anr_missed_pings = 3,' "$LOOK"
check "the record is written" '0273-' "$ROOT/docs/adr/README.md"

echo "hypr look: $PASS passed, $FAIL failed"
((FAIL == 0))
