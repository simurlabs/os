# ADR 0238: Display modes up to the screen's native one

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0028 (the machine layer reads screens from sysfs), ADR 0189 (the Monitors panel: `simurvan monitors list`, `try`, `keep`)
- Changes: `simurvan monitors list` lists only the modes no larger than each screen's native mode, and gives that mode as `native`; `monitors try` refuses the others; the rule for every screen stays `mode = "preferred"`, now held by a test

## Context

Saman (2026-12-19, after installing main's ISO in a virtual machine): the
Display page offered resolutions above the screen's own. A virtual GPU
(VMware's vmwgfx, virtio_gpu) advertises a table of standard modes far
above the window it is shown in; a real monitor may also list modes above
its panel (a TV's 4K input on a 1080p panel). Choosing one gives a picture
scaled down by the host or the monitor, blurred and slow. The same holds
for every external monitor.

## Decision

1. **The native mode is the DRM connector's preferred mode.** The kernel
   sorts a connector's modes with the preferred ones first
   (`drm_mode_sort`) and writes them in that order to
   `/sys/class/drm/cardN-<connector>/modes`. On a real screen that is the
   EDID's preferred timing (the panel's own); on a virtual GPU it is the
   host window's size, which the EDID of a virtual GPU does not know.
   sysfs is read rather than the EDID for that reason, and because the
   machine layer already reads it (`machine::screens`).
2. **Capped in Rust, for every consumer.** `monitor_panel::screens` keeps
   only the modes whose width and height are both at most the native
   mode's, so the Display page, `monitors try`'s check and any later
   consumer see the same list. Each screen is capped by its own connector.
3. **The mode a screen has now stays listed**, even above the native one
   (a rule the person chose before), so the page still shows what is on.
4. **Fallback: no cap.** A connector sysfs does not name (not connected,
   no DRM), or a native mode under which no listed mode fits (a mismatch
   between sysfs and the compositor), leaves every mode listed, as before.
   A connector with no preferred mode lists its largest first, which caps
   nothing either.
5. **A screen plugged in later comes up at its native mode.** The system
   layer's rule for every screen is `mode = "preferred"` (the compositor's
   name for the connector's preferred mode); the machine layer writes the
   same for each screen it finds. Neither ever asks for `highres` or
   `highrr`, which pick the largest mode listed, above the native one on
   a virtual GPU. `monitors apply` keeps the mode a screen has (audit
   RC-21). `tests/hypr_lua_check.py` now fails on any rule that asks for
   the largest mode, and on a rule for every screen that is not
   `preferred`.

## Consequences

- The page lists fewer modes on virtual GPUs and on monitors that accept
  more than they show; a mode above the native one can still be set by
  hand in `~/.config/simurvan/monitors.lua`.
- On VMware the preferred mode is 1280x800 until its guest tools give the
  host's size; ADR 0253 installs them.
- Not checked: a real monitor that lists modes above its panel, or the
  page in VMware itself; the cap is unit-tested on fixture sysfs trees.

## Tests

- `monitor_panel` unit tests: `modes_above_the_native_one_are_not_offered`
  (vmwgfx's table in a 1920x1080 window), `every_screen_is_capped_at_its_own_native_mode`
  (a laptop and an external monitor), `an_unknown_native_mode_caps_nothing`.
- `tests/hypr_lua_check.py`: every screen at `preferred`, no `highres`/`highrr`.
