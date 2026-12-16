# 0198. Sound as a mixer

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Second of the panels Saman asked on 2026-12-16 to be each their own,
  modern, keyboard first and full of their own details.

## Context

The Sound panel was two sliders, speakers and microphone, and a device
list. An app too loud or too quiet meant another program, nothing could go
past 100 percent, and the device list showed even with one speaker and
one microphone. Key hints at the foot of every panel had a fixed height,
so on a narrow panel their second line was drawn over the last row.

## Decision

1. The panel is a plain mixer: one row for the speakers, one for the
   microphone, one for every app playing (a playback stream named by its
   application name; apps recording are not shown). A row is its icon,
   its name, its level, and under them a clear 6 px bar with a square
   knob where the level stands. Nothing else: a first look says what is
   what. (A first version with boxed columns of steps was too busy;
   Saman asked for minimal and a visible bar and knob on 2026-12-16.)
2. The speakers and each app go to 150 percent. A small mark shows where
   100 is; past it the bar is drawn in the warning colour. The
   microphone stops at 100.
3. Keys: Up and Down pick a row, Left and Right set it by 5 (Shift by
   1), 1 to 9 jump to 10 to 90 percent and 0 to 100, M mutes. Moving a
   muted row unmutes it. A click or drag on the bar sets it; a click on
   the icon mutes. The row last chosen keeps the keyboard when an app
   starts or stops.
4. The device list shows only when there is a choice (more than one
   speaker or microphone); the one in use has a check.
5. Key hints are as tall as their lines, so they wrap downward on every
   panel.

## Consequences

- An app's level is set where the speakers are, without another program.
- Over 100 percent can distort; the colour says so.
- Measured headless (pixman, 11 runs each, `open sound` until the first
  pixel changes): 194 ms before, 214 ms after. Not measured on real
  hardware.
- Previewed with a real PipeWire and WirePlumber in the sandbox: two null
  sinks, a null source and two playback streams; not with real sound
  cards or apps.
- Not yet: a live microphone level meter, balance, headset profiles.
  Quickshell does not give peak levels; they need their own backend.
- Tests: `tests/shell_sound_test.sh` (fails before this change).
