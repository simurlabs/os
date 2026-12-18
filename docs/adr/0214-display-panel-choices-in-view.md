# ADR 0214: Display names the screen first and shows every choice

- Status: proposed (2026-12-17)
- Builds on: ADR 0203 (the Display panel), ADR 0189 (trying a screen change), ADR 0200 (how panels answer a person), ADR 0213 (Sound)

## Context

Saman (2026-12-17) asked for the panels to be redesigned one by one in
the draft PR that prepares the desktop shell, Display (the panel behind
the monitor icon) after Sound. The panel opened on a resolution in large
type without saying which screen it was; resolution, refresh rate, scale
and rotation each hid their choices behind Left and Right, so a person
could not see what was possible; "Scale" said nothing about text; a
change waiting was only a colour; the map of screens gave names only;
night light was a word, not a switch.

## Decision

1. The answer first: the screen's name in large type ("Built-in screen",
   or the screen's own name), and under it its size, rate, text size and
   the space it leaves ("2880 × 1920 at 120 Hz · text 2×, space of
   1440 × 960").
2. A change waiting is said as what will change ("120 Hz to 60 Hz, text
   2× to 1.5×. Enter tries it.") in the accent colour, in place of that
   line.
3. Resolution, refresh rate, text size (was Scale) and rotation show all
   their choices as chips. The chip in use has the accent edge; the chip
   chosen to try is filled. Left and Right move the choice with the same
   rules as before (a new size takes its fastest rate and a scale it shows
   sharp); Enter, A, or a click on the chosen chip tries it for 15 seconds
   (ADR 0189), Enter keeps it, Esc puts it back.
4. The refresh rate says how it feels (smooth, smoother, standard); text
   size says the space it leaves.
5. Night light is a switch.
6. The map of screens, shown with two or more, gives each screen's size
   and rate under its name when there is room.
7. The words live in `shell/services/Display.js`, plain functions tested
   without Quickshell or Hyprland.

## Consequences

- What a screen can do is visible at once; nothing is hidden behind a key.
- The panel is a little taller with many resolutions; the chips wrap.
- `tests/shell_display_test.sh`, `tests/shell_hci_test.sh` and
  `tests/shell_logic_test.sh` hold it; earlier expectations changed: the
  size as the large line, rotation names (Turned right, Turned left),
  Scale, rows that step with arrows, A as the key shown to try.
- Not checked on real screens; previews use a stand-in screen list. The
  waiting change, the countdown, the keyboard and clicks were not tried in
  the preview (no keyboard or pointer there).
