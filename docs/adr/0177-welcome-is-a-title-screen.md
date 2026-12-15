# 0177. Welcome is a title screen

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Amends [0084](0084-the-simurgh-gathers-flies-and-lands.md) decisions 1
  to 3 for *Welcome* alone (the journey from *Keyboard* on keeps them);
  its body is not edited.

## Context

*Welcome* was the journey's first step dressed like every other: the
gathering Simurgh (two of its thirty birds home), the thread through the
eight steps, a card with a heading and a paragraph, a ticked "This
computer is ready", the USB stick's verdict with its own tick, and four key
caps under it (Enter, W, R, Esc). Saman's review of the console installer:
the first screen should be very minimal, beautiful and distinctive, and
everything on it was a cliché of installers (the card, the step thread, the
key hints, the ticks). What he asked for, in full:

- under the Simurgh only *Welcome to Simurvan* and *Press Enter to
  continue*; no Persian, no card, no thread, no key hints, no ticks;
- Enter begins the journey, which keeps its chrome from *Keyboard* on;
- W (Wi-Fi), R (repair an installed Simurvan) and Esc (leave) still work,
  unshown;
- checks that pass say nothing; one that fails says so in one quiet line
  with how to see more, and the safety is unchanged: a USB stick that
  failed its check still blocks the install at *Summary*;
- the bird whole and at rest, not the thirty birds gathering, with one
  light wave as the screen arrives, every frame the same on every run, and
  any key skipping it.

## Decision

1. **Welcome draws itself.** Nothing but the night ground, the Simurgh, and
   under it, centred, *Welcome to Simurvan* in linen and, a blank line
   below, *Press Enter to continue* in dusk. No card, no thread, no
   heading, no key caps, no tick (the summary's "intact and signed" tick
   becomes a dot too). `keys()` is empty on *Welcome*.
2. **The bird whole, as large as it sits calmly.** The full mask, every
   feather in gold (no hairline rim, no thirty birds), at the largest of its
   widths (84 and 72 cells are added for big consoles) whose height is at
   most seven tenths of the screen and leaves room for the words and a
   margin; the block of bird and words sits a little above the middle. At
   rest the head and the wing's upper edge are bright gold, the plumes' tips
   ember, the rest gold, edges drawn flat in their own tone. Inner lines
   too fine for the size (single night sub-cells the gold closes in, and
   pockets of up to six) are filled in the dimmest gold around them and
   crumbs of one or two lit sub-cells are put out, so a small bird reads as
   one shape, not specks; the eye stays open, and the plumes' and the
   wing's separations stay where they are wider than that.
3. **One wave of light on arrival.** When the installer starts, the bird
   is there in ember and one band of light runs over it from head to tail
   in 30 frames (1.8 s at the journey's 60 ms), leaving it in its gold; the
   title fades in from frame 14, the prompt from frame 20. The frames are a
   pure function of the frame number: the same on every run. Any key ends
   the arrival and still does what it does. Coming back to *Welcome* from
   another screen, and with a screen reader, it is there as it stays.
4. **Silent keys, said to a screen reader.** Enter begins the journey; W,
   R and Esc work as before without being shown. Started from the ISO's
   screen-reader entry (`accessibility=` on the kernel command line, any
   value but `off`, `0` or `no`), *Welcome* adds one line naming W, R and
   Esc, since a listener cannot discover unshown keys.
5. **A failing check is one quiet line.** Passing checks, and a USB stick
   check still running, say nothing. Otherwise, under the prompt, one line
   each, ending "— press D for details" (D in a key cap, the one cap on the
   screen):
   - clay: *This computer is not ready for Simurvan* (a failed check or a
     hardware *stop*: legacy BIOS, Secure Boot on); *The USB stick could
     not be verified* (damaged, or could not be read);
   - amber: *The USB stick is not signed by Simurvan's release key*; *The
     USB stick was not checked*.
   D opens the details under it (each failed check, each *stop* with what
   to do, the stick's verdict) and closes them. Enter on a computer that is
   not ready opens them and says what stops the install, as before it said
   so in words; the install still cannot begin there.
6. **Safety unchanged.** The stick's verdict is still said in full on
   *Summary*, where Enter begins the install, and a stick that failed its
   check still blocks it there (ADR 0084, ADR 0092 untouched).

## Consequences

- The first screen is calm and the installer's identity is the bird and
  the name; the journey's chrome begins where the journey does.
- A screen's keys are no longer all on it: W, R, Esc and D on *Welcome*
  are learnt from the documentation, or heard with a screen reader. D is
  shown whenever there is something to read behind it.
- `--render DIR` also writes `.cells` files (glyph, colour, ground per
  cell) for *Welcome*'s frames at 120x33 and 80x25, and
  `packaging/console-font/screen.py` draws one as the Linux console would,
  in the shipped font and the exact palette, for review without a VM.
- The journey's bird (*Keyboard* on) is unchanged; whether it should also
  stay whole is an open question for later.
