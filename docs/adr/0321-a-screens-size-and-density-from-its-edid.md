# ADR 0321: A screen's size and pixel density, from its EDID

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0189 (`simurvan monitors list`), ADR 0238 (the native mode from sysfs), ADR 0254 (the panel's screens)
- Changes files: `crates/simurvan-cli/src/machine.rs` (`edid_size`, `Screen.size`), `crates/simurvan-cli/src/monitor_panel.rs` (`facts`, `Screen.inches`, `Screen.ppi`); tests in each

## Context

The Display panel is to name the chosen screen's facts in one quiet row
(approved by Saman on 2026-12-25): its resolution, its size in inches,
its pixel density and its refresh rate. The resolution and the refresh
are in `monitors list` already. The size is not, and a density needs a
size good to the millimetre: a 27-inch 4K screen is 597 x 336 mm, but
its EDID's base block says 60 x 34 cm, which gives 26.9 or 27.3 inches
depending on rounding, and 161 to 164 ppi.

An EDID says the size twice: the base block in whole centimetres (bytes
21 and 22, what the kernel and Hyprland report), and each detailed
timing in millimetres (the first at bytes 66 to 68). Vendors leave
either wrong: a projector says 0 x 0; some screens put an aspect ratio
(16 x 9) in the timing's millimetres, or in the base block.

## Decision

1. **`machine::edid_size`**: the timing's millimetres when they agree
   with the base block to within its own centimetre (10 mm each way);
   the base block when they disagree (the kernel's reading, the one
   vendors get right more often); the timing alone when the base block
   has no size. `edid_mm`, the kernel's reading that the scale is chosen
   by, is unchanged.
2. **`monitor_panel::facts(px, mm)`**: the diagonal, `hypot(w, h) / 25.4`
   to a tenth of an inch, and the density, the pixels' diagonal over it,
   rounded. The pixels are the native mode's (ADR 0238), the screen's
   own, not the mode it is set to; else the mode now. A size is no size
   when it cannot be the screen's: under 2 or over 400 inches, or a
   shape more than 10 % off its pixels' shape in either orientation (an
   aspect ratio passed for millimetres, a screen turned a quarter read
   either way). Then `inches` and `ppi` are `null`, and the panel says
   neither.
3. `monitors list` gives each screen `inches` and `ppi` (`null` when
   unknown). Nothing else reads them; no choice is made by them.

## Consequences

- The panel can say "27 in, 163 ppi" for that screen, and nothing for a
  projector or a screen whose EDID gives no size that fits.
- One more read of a file the panel already reads (`edid`, beside
  `modes`), no new process.
- Unit tests: `edid_size` (agreeing timing, an aspect ratio in the
  timing, no base size, none), `facts` (27-inch 4K, 14-inch 2880 x
  1800, turned, aspect ratio, wrong shape, projector, nonsense), and the
  panel's screen with a fake sysfs and EDID.

Not checked: real screens' EDIDs beyond the test values; non-square
pixels (no desktop screen has them).
