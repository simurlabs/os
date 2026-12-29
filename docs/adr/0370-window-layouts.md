# ADR 0370: Window layouts, each workspace its own: Tile, Main, Scroll, Stack and Float

- Status: accepted (2026-12-29; Saman approved the proposal and its renders at 12:22)
- Date: 2026-12-29
- Builds on: ADR 0028 (the three layers), ADR 0196 (one list of actions), ADR 0273 (a new window opens right or below), ADR 0340 (the System tab), ADR 0342 (one Esc), ADR 0346 (one light), ADR 0367 (the menu's look on the bar and panels)
- Changes: `system/usr/share/simurvan/hypr/layouts.lua` and `dialogs.lua` (new), `hypr/simurvan.lua` (loads the module before the sections), `hypr/keys.lua` (four window actions), `actions.json` (SUPER+Y, SUPER+SHIFT+Y, SUPER+[, SUPER+], the menu's Layouts), `shell/settings/layouts.json` (new layer), `shell/services/Layouts.qml` (new), `shell/services/Layers.qml` (the layouts section), `shell/bar/LayoutSwitch.qml` (new), `shell/bar/Bar.qml` (the glyph, its dots and count), `shell/services/LayoutsLogic.js` (new), `shell/launcher/layouts/` (new page), `shell/launcher/system/SystemView.qml` (the Layouts tile), `shell/components/Icons.js` (seven glyphs drawn by us), `crates/simurvan-cli/src/layouts.rs` and `main.rs` (`simurvan layouts`), `docs/KEYBINDINGS.md`, tests

## Context

Item 7 of Saman's list (2026-12-29). Every workspace was dwindle: no
switcher, no per-workspace layout, nothing in the menu. People on a wide
screen squeezed windows into slivers; people writing code wanted one big
window; people coming from stacking desktops wanted windows to keep their
size.

Since Hyprland 0.54 the layouts are part of the core and can be set per
workspace with `hl.workspace_rule({ workspace = "2", layout = "..." })`;
0.57, the version we ship, has `dwindle`, `master`, `scrolling` and
`monocle`. Two traps were known from the proposal: a rule `hyprctl eval`
adds is gone after `hyprctl reload`, and the `name:` workspace selector no
longer matches in 0.57. `hl.workspace_rule` replaces an earlier rule for
the same workspace string (`replaceOrAdd`), and an unknown layout name
quietly falls back to dwindle (`WorkspaceAlgoMatcher::algoForNameTiled`),
so a switch must be read back, never trusted.

## Decision

1. **Five layouts, plain names**: Tile (dwindle, the default), Main
   (master), Scroll (scrolling), Stack (monocle) and Float, our own mode.
   No plugin and no hyprpm.
2. **Float** enables a named window rule floating every new window on the
   workspace, floats every tiled window there and marks it with the tag
   `simurvan-float`; a window opened there later is marked too unless it
   is a dialog. Leaving Float tiles only marked windows and takes the mark
   off; windows floated with SUPER+T, and dialogs, stay floating.
3. **One owner**: `simurvan layouts set [--workspace N] LAYOUT` takes a
   lock beside the state file, keeps the pick in
   `$XDG_STATE_HOME/simurvan/layouts.json`, applies it through
   `hyprctl eval 'simurvan_layout_set("N", "layout")'` (the bare number),
   and reads `hyprctl -j workspaces` back (`tiledLayout`; Float: no tiled
   window left). A switch that did not hold is undone whole: the layout
   before comes back, Tile when that one does not hold either, the file
   says what holds, and one notice says "Scroll didn't switch on —
   Workspace 3 stays in Main." A workspace not made yet takes the pick
   when it is. Hyprland not answering changes nothing. A name it does not
   know is Tile, in the state file, in the settings, in Lua and in Rust.
4. **Persistence**: every read of the config (start, `hyprctl reload`,
   a Hyprland restart, a reboot) runs `hypr/layouts.lua`'s `load`, which
   puts every kept pick back. Nothing is lost to a reload.
5. **A new workspace takes its screen's layout once**: wide (2.1:1 or
   wider) Scroll, tall (portrait, a turned screen included) Main with the
   main window on top (`layout_opts.orientation = "top"`), any other Tile.
   It is applied when the workspace is made (`workspace.created_early`,
   also `created` and, after a reload, every workspace with no pick) and
   kept by `simurvan layouts adopt N LAYOUT`, so it never changes under
   the person. Nothing switches by the number of windows.
6. **Settings** are a layer like the shell's (ADR 0028):
   `shell/settings/layouts.json` (system) → `/etc/simurvan/layouts.json` →
   `~/.config/simurvan/layouts.json`, read by the Lua module, the shell
   (Layers) and Rust: `wide`, `tall`, `other`, `single` (centred or full),
   `dialogs` (true) and `bar` (always, changed or never). The proposal had
   them in the look section's Lua layers; a JSON layer is read the same by
   all three readers and written by one (`simurvan layouts config`, which
   merges into the user's layer and never writes over a broken file). The
   bar's default is the one line `"bar": "always"` in the system layer.
7. **One window on a wide screen** is centred at 16:9 with
   `layout.single_window_aspect_ratio`, tolerance 0.08. The option is one
   for every screen, so it is set only while no screen is tall or squarer
   than 3:2 (it would box the window there); 16:9, 16:10 and 3:2 screens
   fall inside the tolerance and are untouched. It is looked at again when
   a screen comes or goes. "Full width" turns it off.
8. **Dialogs and pickers** float, centred, never larger than 90 % of the
   screen, from one list (`hypr/dialogs.lua`: classes and titles matched
   whole), and the picture-in-picture window floats pinned in a corner,
   keeping its shape. The portal's file chooser rule in `rules.lua` stays
   as it was, always on.
9. **The switch, SUPER+Y** (SUPER+SHIFT+Y the one before): Hyprland's
   config owns its keys in a submap, so they work the same while the
   shell restarts. It opens with the next layout lit; Y or the arrows
   move the light; letting go of SUPER (polled every 60 ms while it is
   open, since a release bind for a modifier misses a quick tap) or Enter
   applies through `simurvan layouts set`; Esc or any other key cancels.
   The shell draws it from the events the module posts
   (`custom>>simurvan-layouts open|lit|close`): five tiles, one light
   (the soft fill), a small saffron dot on the current layout, no title,
   no key hints; it takes no keys; a click applies a layout, a click
   outside closes it.
10. **Narrower and wider, SUPER+[ and SUPER+]**, one pair for every
    layout: Tile and Float resize the window by 5 % of the screen's width,
    Main changes the main window's share (`mfact ±0.05`), Scroll steps the
    column's width (`colresize ±conf`), Stack shows the window before or
    after (`cycleprev`/`cyclenext`). SUPER+ALT stays the person's.
11. **Settings → Look → Layouts**: the five layouts of the workspace in
    front as pictures (the chosen one ticked), then Screens (wide, tall,
    other), then Window rules (Dialogs float, One window on a wide screen:
    Centred or Full width) and Show on bar (Always, Only when changed,
    Never). The menu's look: the name alone as header, soft fill, no
    accent line, no key hints, one light. The menu's search finds it by
    layout, tiling, scroll, master, stack, monocle and float.
12. **The bar's glyph**: after the workspace numbers, muted, the layout
    of that screen's workspace; Always by default, Only when changed shows
    it only while the workspace is not on its screen's layout. A click
    opens the switch. No polling: the state file is watched. On Scroll it
    adds small tape-position dots (one a column, up to five, the focused
    one lit) and on Stack "2 / 4" (which window of how many, in the order
    Hyprland lists them), both muted; the windows are read again only on
    a window event, and only while a screen shows Scroll or Stack. Not on
    a bar at the side. The logic is `shell/services/LayoutsLogic.js`.
13. Every glyph (the five layouts, two screen shapes) is drawn by us on
    the icons' grid and stroke.

## Left out

Custom Lua layouts, window groups or tabs, per-app
layouts and touchpad gestures for the Scroll strip. Blur, rounding,
wobble and bar styles are other items.

## Consequences

- A person's pick survives everything that reads the config again.
- Two readers of the settings (Lua, the shell) and one writer (Rust).
- `tests/hypr_layouts_test.sh` runs the module under Lua 5.4;
  `tests/shell_layouts_test.sh` reads the files; Rust unit tests cover
  the state, the layers, the lock, the read back and the revert. The live
  switch on a real Hyprland (each layout read back, then after
  `hyprctl reload`) is not in the ISO E2E yet.
