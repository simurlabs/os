# ADR 0371: Glass and Rounded corners, two switches on the Appearance page

- Status: proposed (2026-12-30; Saman asked for both, "simple and clean, chosen at a glance, keyboard-first, stable and light", with a frosted glass like another Rust desktop's)
- Date: 2026-12-30
- Builds on: ADR 0195 (the Appearance page), ADR 0242 (the GPU: no effects where Hyprland draws in software), ADR 0245 (the shell's own shape), ADR 0249 (the edge like the windows), ADR 0306 (a setting found is the setting), ADR 0311 (a setting in plain words), ADR 0340 (Settings), ADR 0345 (the menu opens at once)
- Changes: `crates/simurvan-cli/src/appearance_panel.rs` and `main.rs` (`appearance set --glass on|off --rounded on|off`, `get` says `glass_here` and `corner`), `system/usr/share/simurvan/hypr/look.lua` (a comment), `actions.json` (two switches in Style), `shell/services/Appearance.qml` (`glass`, `corner`, `glassy()`), `shell/components/Surface.qml` and `Card.qml`, `shell/bar/Bar.qml`, `Osd.qml`, `Toasts.qml`, `shell/launcher/Launcher.qml` (the strip of tabs), `shell/launcher/appearance/AppearanceView.qml`, `shell/launcher/system/SystemView.qml`, `shell/services/MenuText.js`, `LiveSettings.qml`, `Menu.qml`, `docs/CLI.md`, tests

## Context

Items 8 and 10 of Saman's list. The desktop was square and opaque on every
theme (ADR 0185, 0245, 0273) with no way to ask for anything else short of
writing Lua. People coming from desktops with a frosted glass want a frosted,
see-through shell and soft corners; people who like it square
must keep it exactly as it is.

What decided the shape:

- Saman asked for two plain choices, understood at a glance, no sliders and
  no explanations; reachable from the keys; stable and cheap.
- The desktop Saman pointed at splits its frosted glass into four surfaces
  and two sliders; its default is a medium dual-Kawase blur at a middle
  opacity, and it keeps maximised apps solid. Hyprland's blur is dual
  Kawase too.
- Hyprland can only make a whole window see-through (`opacity`), text and
  all; only the app itself can make just its background see-through.
- The menu must stay effect-free in QML (ADR 0345, `menu_perf_test`): no
  `ShaderEffect`, `MultiEffect` or layer, so the shell cannot clip a page
  to rounded corners, and must not blur anything itself.
- Where Hyprland draws in software, blur costs every frame (ADR 0242).

## Decision

1. **Two switches**, kept in `~/.config/simurvan/appearance.json` as
   `glass` and `rounded`, both off by default (an older file reads as off):
   `simurvan appearance set --glass on|off --rounded on|off`.
2. **Glass** is one look, that default frost:
   - Hyprland's blur on (size 10, 3 passes, a little grain 0.02, colours
     kept alive by vibrancy 0.25); the focused window at 0.97, the others
     at 0.9; a fullscreen window stays whole (`fullscreen_opacity`), and so
     do mpv, imv, VLC and Loupe (a rule), so a picture or a film is never
     dimmed;
   - the shell's layers (`simurvan-island|menu|panel|shelf|osd|notifications|identify`)
     blurred behind by a named layer rule, `ignore_alpha 0.4`;
   - their surfaces keep the theme's colour at 70 % (dark) or 78 % (light)
     (85 % and 93 % since ADR 0378, so words read over anything behind),
     always over that threshold, and the card's shadow lighter (0.45 at its
     darkest) so it stays under it: only the card is frosted, never a halo;
   - all of it in the page's own block of `look.lua`, with the gaps, so a
     reload keeps it, and `hyprctl eval`'d at once. Off writes every value
     back (opacity 1, blur off, the rules disabled), so no restart either way;
   - only where the GPU draws: the block asks `hypr/gpu.lua` and turns
     nothing on where every card draws in software, and gpu.lua's own
     settle turns blur off there again after each read. `appearance get`
     says `glass_here` by the same rule (`machine::gpus`), and the page and
     Settings show the switch dimmed with "Needs a GPU".
3. **Flat unless rounded.** Without Rounded corners the whole shell is
   flat and square: the menu, the panels, the tiles, the fields, the chips
   and every hover's light (Saman, 2026-12-30: "only round when I choose
   Rounded corners; then the whole shell is round"). `Theme.radiusInner`,
   `radiusSmall` and `radiusPill` are 0 unless the theme file is rounded;
   a dot, a slider's knob and the switch stay round, as they are shapes,
   not corners.
4. **Rounded corners** is one radius, 12 px (`ROUNDING`; 8 px,
   `ROUNDING_CONTROL`, for what sits inside), put on the theme by `dress`
   (`window_rounding`, `radius_window`, `radius_control`), so everything
   that reads the theme follows at once: Hyprland's windows, the GTK apps'
   `--window-radius`, the launcher and notification files, the lock
   screen's controls, and the shell, which reads `radius_window` from its
   theme file (`Theme.rounded`) with no new dependency between its
   services. Off, the theme's own corners (square on every built-in):
   - the shell: `Surface` (the menu, the panels, the shelf, the tray menu),
     `Card` (the dialogs and the switcher), the notice and the notification
     cards at 12; tiles, fields and hovers at 12 or 8; fields, chips and
     tabs as capsules. The menu's strip of tabs, the one thing that touches the card's
     edge, rounds its own outer corners on whichever side it stands; every
     other page is padded well inside the corners, so nothing is clipped.
     The bar stays square: it runs edge to edge.
5. **Keys first.** Both are on the Appearance page right under its
   picture, side by side, one soft tile each: Tab reaches each switch,
   Space or Enter flips it, the tile lights as a row does. The menu finds
   them as switches (Style: "Glass", "Rounded corners"; the row is the
   switch, ADR 0306), plain words set them ("glass on", "blur off",
   "rounded corners on", ADR 0311), and Settings → Look lists both, flipped
   where they stand without closing the menu.
6. **Cheap.** No effect in QML; the shell only changes a colour's alpha and
   a rectangle's radius. The compositor does the one blur, on the GPU.

## Consequences

- Opaque stays the default; the shell's inner corners (tiles, fields,
  hovers) become square by default, the windows and the shell's cards
  stay as they were until a switch is flipped.
- A whole window is see-through with Glass, never only its background;
  the focused one is nearly whole so its text stays crisp.
- An app's own popups are blurred only when the app draws them see-through.

## Tests

`appearance_panel.rs` (defaults and an old file, rounded windows and a
theme's own corners, the Glass block on and off, the block written twice,
`glass_here` on a fake sysfs), `tests/hypr_lua_check.py` (the block
`appearance set` writes, on and off, checked against Hyprland 0.57.2's own
API), `tests/shell_appearance_test.sh` (the page, the surfaces, the layers
Glass names exist, the menu, words and Settings), `tests/menu_perf_test.sh`
and `tests/shell_system_tab_test.sh` updated.
