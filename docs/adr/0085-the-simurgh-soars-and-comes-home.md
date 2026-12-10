# 0085. The Simurgh soars and comes home: *Done* says how long the install took

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Amends: [0084](0084-the-simurgh-gathers-flies-and-lands.md) decision 5 (what *Done* plays after a finished install, and what it then says) and decision 7 (what the tests assert of it); the stopped install's landing stays exactly as 0084 says
- Builds on: [0084](0084-the-simurgh-gathers-flies-and-lands.md) decisions 2, 3 and 6 (the bird from its mask in quadrant sub-cells, the gold ramp, the thread), [0027](0027-image-install-rescue-and-verified-boot.md) (the recovery key shown once and typed back)

## Context

After a finished install, ADR 0084's Simurgh grew to its full size in the
middle of the screen, beat its wings, climbed on a banking arc and left at
the top; the words then settled in under a small mark of it. Saman,
2026-12-11 00:05 to 00:14 +03:30: at the end of a successful install the
Simurgh must not fly off the screen. It does a creative flight that stays
on the screen, returns exactly to the place and pose it had (the calm bird
at the top), and only once it has settled the words come, as Omarchy says
it: *Simurvan installed in M:SS*, the real time the install took. The
flight very precise and natural, the tail opening (fanning) precisely and
naturally as it flies and folding again as it settles; not pixel-y or
jerky: smooth sub-cell motion, continuous turning, a higher frame rate, an
eased settle with a little overshoot and a damped spring. Then: the moment
should express *installed*: the gold thread finishing with one light along
it, the soar, a soft glow through the bird from head to tail once it is
home, the line with the time in gold, one quiet line of what was made (from
the plan, no secret), then the recovery key and the rest.

## Decision

1. **The bird stays where it is.** *Done* after a finished install keeps
   the bird of every other step: the same size and place at the top (no
   smaller mark), and its card is laid out under it for all its words from
   the first frame, so nothing moves as they come in. The install's card
   opens out into *Done*'s over its first 12 frames, eased.
2. **The soar** (`simurgh::soar`, 120 frames at 33 ms: 4 s; any key goes
   straight to the settled screen). Frame 0 and frame 120 are the bird at
   rest at home, the same to the sub-cell (and every frame from 117).
   - *Crouch* (10 frames): it sinks, leans forward, lifts its wings back,
     its tail beginning to spread.
   - *Leap*: three full wing beats (up, through, down; the wing a plane
     hinged on the shoulder seen from the side, as in 0084), the tail
     trailing each beat a little late, along a loop round the screen: a
     centripetal Catmull-Rom spline through twelve points (out to the
     right, down the right side, across the bottom, up the left side, back
     along the top), flown by arc length with a speed profile (a leap at a
     third of its speed, up to speed within the beats, faster down the dive
     and over the bottom, slower up the climb, braking to nothing into
     home), so its speed is natural and not tied to the spline's knots.
   - *Carried as one*: moved by fractions of a sub-cell, pitched along its
     path (at most 28 degrees, the bird's own pitch so it does not jump as
     it turns), a little nearer and larger at the bottom of the loop (up to
     12 %), and where its way across changes sign it turns about over 8
     frames, seen narrower halfway, as a bird turning on a ring. Every
     sub-cell is sampled at six points mapped back through the carry and
     the pose exactly, so it moves, turns and grows smoothly; a partly
     covered sub-cell is a step darker (0084), and with true colour a
     sub-cell it only touches lights its cell's ground a little and a cell
     takes the exact mean of its tones between two of the ramp.
   - *Wings by the climb*: they beat where it climbs and hold, a little
     lowered, where it glides or dives.
   - *The tail fans* (a new `fan` in the pose: each tail feather's angle
     from the tail's middle line grows by 1 + fan about its root): a little
     with each beat and each turn, wide as a brake in the flare (16 frames
     before home: nose up 11 degrees, wings raised back), with a lag so it
     follows the body rather than snapping; it folds as the bird settles
     and is closed (0) at rest.
   - *Landing*: it touches home with no speed left, sinks under its weight
     and springs back once (a damped spring), the wings fold back down and
     the tail closes, all dying away by frame 117.
   - Fast stretches leave a faint after-image of the frame before (dim
     gold); a few feathers leave the wing's tip on the first downstrokes
     and the tail as it brakes, each falling and fading over its own life,
     none left once the bird is home. A soft warm light follows the bird
     where the terminal has true colour.
   - Nothing is ever drawn off the screen or on the keys' row: the loop is
     sized to the screen and every frame's box (every inked point of the
     mask taken through the pose and the carry) is moved back on where it
     would leave. Where the screen has no room for the loop (80x25 has), the
     bird stays home and *Done* is settled at once.
3. **Installed.** As *Done* comes, one light runs along the gold thread
   from end to end (20 frames). Once the bird is home, a wave of light runs
   through it from its head to the tips of its tail and (true colour) a glow
   swells around it and fades (18 frames). Then the first line is typed in,
   three characters every two frames: *Simurvan installed in 2:07*, the
   time in gold: minutes and seconds (`0:45`, `12:03`), from an hour
   `1:02:09`; the whole install, from its first step's start to its end.
   Under it one quiet line of what was made, from the plan: the disk by
   model and size, *encrypted* when it is, and `user@computer`; then the
   recovery key and the rest, each fading in. The frames after the soar
   are 30 a second too (52 frames).
4. **The recovery key's QR code beside its words** where the card cannot
   hold it under them below the bird (the installer's 160x50 console): the
   card is then 112 columns wide (else 96), the key's lines centred beside
   the code. Where neither fits, the words alone, as before.
5. **The words**: *Simurvan installed in M:SS* replaces *Simurvan is
   installed.* on *Done* only. The unattended install's last line (`ok
   Simurvan is installed. Remove the USB stick ...`), which the E2E logs
   and `tests/e2e/*.sh` look for, is unchanged.
6. **Tests**: the soar's first and last frames are the bird at rest at
   home to the sub-cell at 80x25, 100x34, 160x50 and 240x67; every frame's
   box is on the screen and off the keys' row, the same every time and
   drawn in under 60 ms (test build) at 80x25, 120x40, 160x50 and 240x67;
   the loop reaches down the screen and to both sides, faces left across
   the bottom (nearer) and right again at home, and no frame jumps from the
   one before (position, pitch, facing, size); the crouch, three beats
   down and up; the tail spread mid-flight, wide in the flare, folding,
   closed at rest; a fanned tail drawn wider than a closed one; a small
   screen keeps the bird home; the glow's last frame is the bird at rest;
   the clock's format; the install timed from its first step and reset by
   R; the thread's light once; *Done*'s words only after the bird is home,
   typed in, the QR code on 160x50 and not on 160x30; any key goes straight
   to the settled screen.

## Consequences

- *Done* takes about 5.7 s to settle after a finished install (the card
  opening and the soar 4 s, the glow and the words 1.7 s); any key skips it
  all, it never delays the install, and an unattended install has no
  screen.
- The installer draws 30 frames a second only during the soar and its
  words; every other screen keeps its 60 ms tick.
- The QR code of the recovery key now sits beside its words on the 160x50
  console (it was under them, with the bird small); smaller screens show
  the words alone, as before.
- The soar moves and fans parts of Saman's logo (the tail about its root,
  the bird pitched and turned about); the logo, its mask and its colours
  are unchanged, and only the installer draws these poses, at his request.
