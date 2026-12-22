# ADR 0273: No glow, and a calm, quick compositor

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0185 (square corners, 2 px border), ADR 0241 (motion)
- Changes: `crates/simurvan-theme/src/render.rs` (the Hyprland target), `system/usr/share/simurvan/hypr/look.lua`; new `tests/hypr_look_test.sh`; `.github/workflows/ci.yml`

## Context

Saman (2026-12-23): remove the light that comes out of the window
borders, and set the compositor up more carefully than other
Hyprland-based desktops do, quick and right on every machine.

The light was the windows' shadow: every built-in theme but one asked for
a "deep" shadow, and the theme file drew it in the theme's text colour,
at 40 % and 32 px, so in a dark theme every window had a pale glow
around its border. Beyond that, several of Hyprland's defaults cost a
little at start or misbehave on some hardware.

## Decision

1. **No window casts a shadow**, in any theme: the theme file sets
   `decoration.shadow.enabled = false` and no range, power or colour;
   look.lua says the same. A theme's `shadow` stays the shell's own (its
   panels). The 2 px square border is the window's only edge.
2. **Settings for every machine** (look.lua), each key held by
   `tests/hypr_lua_check.py` to Hyprland 0.57.2's own list:
   - no tearing (`allow_tearing = false`): async page flips fail on Intel
     i915 with fullscreen VRR and freeze a fullscreen game;
   - no VRR (`misc.vrr = 0`): fullscreen VRR blanks some Intel and AMD
     screens on every fullscreen toggle;
   - an HDR screen stays in SDR for fullscreen (`render.cm_auto_hdr = 0`);
   - no cursor-theme push into GSettings at start
     (`cursor.sync_gsettings_theme = false`): the theme is XCURSOR_THEME
     already, and the push wakes gvfsd and dconf over D-Bus before the
     first frame;
   - "not responding" only after three missed pings
     (`misc.anr_missed_pings = 3`);
   - no scale notice of Hyprland's own (the Display panel says it).
3. **Behaviour that reads as calm**:
   - a border is easy to grab: 8 px beyond it, and the pointer shows it
     resizes there;
   - a new window opens right of, or below, the focused one
     (`dwindle.force_split = 2`), never by where the pointer is;
   - the pointer hides while typing;
   - the scratch workspace hides when the workspace changes.
4. Per machine, the rest stays where it is: `hypr/gpu.lua` (ADR 0242)
   turns blur, shadows and animations off where Hyprland draws in
   software, and draws the cursor itself on virtual GPUs that need it.
   Simurvan's own motion (ADR 0241) is kept.

## Consequences

- Every window sits on the wallpaper with only its border; no glow.
- Fewer D-Bus activations at start; no fullscreen freeze on Intel i915.
- Tests: the Rust test renders every built-in theme without a window
  shadow; `tests/hypr_look_test.sh` holds the look.lua settings.
