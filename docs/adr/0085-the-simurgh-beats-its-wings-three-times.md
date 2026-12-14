# 0085. The Simurgh beats its wings three times where it is: *Done* says how long the install took

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Amends: [0084](0084-the-simurgh-gathers-flies-and-lands.md) decision 5 (what *Done* plays after a finished install, and what it then says) and decision 7 (what the tests assert of it); the stopped install's landing stays exactly as 0084 says
- Builds on: [0084](0084-the-simurgh-gathers-flies-and-lands.md) decisions 2, 3 and 6 (the bird from its mask in quadrant sub-cells, the gold ramp, the thread), [0027](0027-image-install-rescue-and-verified-boot.md) (the recovery key shown once and typed back)

## Context

After a finished install, ADR 0084's Simurgh grew to its full size in the
middle of the screen, beat its wings, climbed on a banking arc and left at
the top; the words then settled in under a small mark of it. Saman,
2026-12-11 00:05 to 00:14 +03:30: at the end of a successful install the
Simurgh must not fly off the screen; it comes back to exactly the place and
pose it had, and only then do the words come, as the third-party distro says it:
*Simurvan installed in M:SS*, the real time the install took; smooth
sub-cell motion, a higher frame rate, an eased settle; the gold thread
finishing with one light, a soft glow through the bird from head to tail,
the time in gold, one quiet line of what was made, then the recovery key.

A first version of this decision (in the same unmerged change) had the bird
fly a loop round the screen and land where it took off. Saman, 2026-12-11
01:00 +03:30, changed it: as soon as the install finishes the Simurgh only
beats its wings, exactly three times, and then slowly and gently returns to
its own resting pose. It does not fly and does not move from its place at
all, but the beating must be very beautiful and theatrical. He also named
what was weak in the wing: beaten down, it looked squashed. Everything
else of the first version stays.

## Decision

1. **The bird stays where it is.** *Done* after a finished install keeps
   the bird of every other step: the same size and place at the top (no
   smaller mark), and its card is laid out under it for all its words from
   the first frame, so nothing moves as they come in. The install's card
   opens out into *Done*'s over its first 12 frames, eased.
2. **Three wing beats** (`simurgh::flap`, 90 frames at 33 ms: 3 s; any key
   goes straight to the settled screen). Frame 0 and frame 90 are the bird
   at rest, the same to the cell (and every frame after). The bird's place
   never moves: no frame carries it anywhere, and its feet stay where they
   are.
   - *Gathering* (7 frames): the wing lowers a little (14 degrees), the
     chest lifts, the head rises, and light gathers into the gold.
   - *Three beats*: up at frames 15, 32 and 46, down at 25, 40 and 53. The
     first is the largest and slowest (down 72 degrees), each next a little
     smaller and quicker (60, 52), a building and fading rhythm; each turn
     is eased as a pendulum swings.
   - *The wing*: it turns about its shoulder from a soft root (none of the
     turn at the shoulder, all of it a seventh of the bird out), so it
     stays joined to the body and nothing is torn from it. Raised, its long
     feathers splay apart, fingered, on the side away from the head; it is
     raised above the logo's pose as far as the room above the bird allows
     (up to 12 degrees where there are two sub-cells of room, as at
     160x50; below the screen's top edge, as at 80x25, never higher than
     the logo's own top). Beaten down and back it is seen a little end-on:
     shorter along its span (at most 16 % mid-stroke), never flattened
     across it, so every frame keeps the feathers' shape (ADR 0084 hinged
     the wing as a plane seen from the side and flattened it). Its outer
     feathers follow on a soft spring: they trail the wing as it turns and
     flick past it at the top and the bottom of each beat. Every step of
     the wing keeps or scales its distance from the shoulder, so a screen's
     sub-cell maps back to the mask exactly.
   - *Layered*: the near wing is in front of the body and the tail, cut out
     of them by a hairline of night wherever it has moved over them, so its
     feathers read over what is behind; the far wing shows behind the body
     in shadow, a little higher, more forward and smaller, and is hidden
     exactly behind the near wing at rest.
   - *The body*: the chest rises a little against each downstroke and sinks
     at each top, a little late (at most one cell, its feet where they
     are), and settles once more as the wing comes home; the head and crest
     follow on the neck, a few degrees, later still.
   - *The tail stands up* (Saman: the whole tail, every plume, held up
     firm and poised through the beats, never drooping): each of its four
     plumes is a spine from the body to its tip (the outer plume, the
     middle one with its long streamer on round under the body to the
     bottom right, the inner one and the short one by the body), and every
     stretch of it past the root, where the plumes are still one, turns
     toward a lifted, straighter curve, so a plume keeps its taper and stays
     joined where it leaves the others. The big tail opens out as the small
     upper plume does (Saman: «اون دم بزرگتر هم باید اینجوری باشه مثل دم
     کوچیکه ک باز میشه»): the middle plume's loop under the body and its
     long streamer uncurl all the way into one long straight plume out
     behind, under the outer one, and the inner plume inside the loop
     straightens beside it; each stretch turns as much more than the last
     as it curled more at rest, so the loop unrolls and never curls back the
     other way. The middle plume is far longer than the room behind the
     bird, so stood up it is seen end-on, drawn in toward the body (its
     streamer to a fifth of its length, its loop less, where it leaves the
     others not at all) and drawn in early as it rises, so it never sweeps
     down out of the bird's room while it uncurls; every other plume keeps
     its length. How far it turns is set at five stations from root to tip,
     each following the wing on a soft spring, those further out later and
     looser: the tips come a few frames behind the root, a little past it
     and back. It rises as the bird gathers itself, is held up through the
     three beats (lifted most just after each downstroke, when the body
     rises) with the whole tail lifted 9 degrees about its root, and eases
     back down into its own curve as the wing folds home, at rest by the
     last frame. The tail no longer fans.
   - *Light*: a soft glow at the top of each beat (the first the
     brightest), a light running out along the feathers on each upstroke,
     and (true colour) a glow that swells round the bird with it.
   - *Home*: from the third downstroke the wing rises slowly back into the
     logo's pose over 1.2 s, eased out, with a small rise past rest and back
     where there is room above the bird; the tail eases back down with it.
   - Every sub-cell is sampled at six points mapped back through the pose
     exactly, so the wing moves by fractions of a sub-cell (the tail's
     feathers are drawn where they land once per frame, four points to a
     mask pixel, so a stood-up plume is whole); a partly covered
     sub-cell is a step darker (0084), and with true colour a sub-cell the
     bird only touches lights its cell's ground a little (fading in and out
     with the flap, so the first and last frames are the bird at rest) and a
     cell takes the exact mean of its tones between two of the ramp. The
     Linux console shows the exact tones.
   - Nothing is drawn outside the bird's own room: its box, a fifth of its
     width either side, two sub-cells above it (as far as the screen has)
     and two below it, the gap before the thread.
3. **Installed.** As *Done* comes, one light runs along the gold thread
   from end to end (20 frames). Once the bird is at rest, a wave of light
   runs through it from its head to the tips of its tail and (true colour)
   a glow swells around it and fades (18 frames). Then the first line is
   typed in, three characters every two frames: *Simurvan installed in
   2:07*, the time in gold: minutes and seconds (`0:45`, `12:03`), from an
   hour `1:02:09`; the whole install, from its first step's start to its
   end. Under it one quiet line of what was made, from the plan: the disk by
   model and size, *encrypted* when it is, and `user@computer`; then the
   recovery key and the rest, each fading in. The frames after the flap are
   30 a second too (52 frames).
4. **The recovery key's QR code beside its words** where the card cannot
   hold it under them below the bird (the installer's 160x50 console): the
   card is then 112 columns wide (else 96), the key's lines centred beside
   the code. Where neither fits, the words alone, as before.
5. **The words**: *Simurvan installed in M:SS* replaces *Simurvan is
   installed.* on *Done* only. The unattended install's last line (`ok
   Simurvan is installed. Remove the USB stick ...`), which the E2E logs
   and `tests/e2e/*.sh` look for, is unchanged.
6. **Tests**: the flap's first and last frames (and every frame after) are
   the bird at rest cell for cell, on the console and in true colour, at
   80x25, 100x34, 120x40, 160x50 and 240x67; the bird's place never moves
   (its feet fixed, its body's middle never across and at most one cell up
   or down); exactly three tops of beats, each beat less deep and quicker
   than the last, gathered first, splayed at each top, no frame turning the
   wing much further than the last; every plume of the tail held higher
   and straighter (its free end curling less) all through the beats, the
   big tail (the middle plume's loop and streamer, and the inner plume)
   uncurled at least as far as the small upper plume (how much of its
   turning from where it bends to its tip is left), the middle one to under
   half its curl, its
   tips a few frames behind its root, lifted more just after each
   downstroke than at the top before it, no frame moving it much further
   than the last, at rest by the last frame, and every feather of it
   drawn where it lands (each maps back to its place at rest wherever its
   plume keeps its length; where the big plume is drawn in, to one of its
   own feathers that lands there too); the wing
   never squashed (it covers 72 % to 140 % of what it covers at rest in
   every frame) and its turn undone exactly; every frame drawn only in the
   bird's room, the same every time and in under 60 ms (test build) at
   80x25 to 240x67; the wing raised only as high as there is room; the top
   of each beat glows; the glow's last frame is the bird at rest; the
   clock's format; the install timed from its first step and reset by R;
   the thread's light once; *Done*'s words only after the bird is at rest,
   typed in, the QR code on 160x50 and not on 160x30; any key goes straight
   to the settled screen.

## Consequences

- *Done* takes about 4.7 s to settle after a finished install (the card
  opening and the flap 3 s, the glow and the words 1.7 s); any key skips it
  all, it never delays the install, and an unattended install has no
  screen.
- The installer draws 30 frames a second only during the flap and its
  words; every other screen keeps its 60 ms tick.
- The QR code of the recovery key now sits beside its words on the 160x50
  console (it was under them, with the bird small); smaller screens show
  the words alone, as before.
- The flap moves parts of Saman's logo (the wing about its shoulder, its
  feathers splayed, the head on its neck, the tail stood up, and a shadow of
  the far wing); the logo, its mask and its colours are unchanged, and only
  the installer draws these poses, at his request.
