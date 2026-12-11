# 0084. The Simurgh gathers, flies and lands: the installer without *This computer*

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Supersedes: [0025](0025-trusted-medium-and-hardware-report.md) decision 3 in part: where the hardware report is shown (no screen of its own); what it holds, when it blocks and where it is saved stay as 0025 says
- Amends: [0023](0023-dual-boot-free-space-and-boot-look.md) decision 7 (what *Done* plays); [0069](0069-the-summary-replaces-the-typed-disk-path.md) (the card's surroundings: the rail of steps becomes a thread over the card; the summary, its two confirmations and the card itself stay)
- Builds on: [0033](0033-keyboard-before-unlock.md) (the keyboard first, and No preselected for encryption when it cannot unlock the disk: unchanged), [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) (only the Simurgh from power-on to the installer)

## Context

The guided installer had nine steps in a rail at the card's left, and a
screen of its own after the keyboard, *This computer*, listing the
hardware report row by row (ADR 0025 decision 3). That screen asked
nothing: on almost every machine every row is *ok* or a *note*, and a
person pressed Enter past a table of graphics, Wi-Fi and memory to reach
the question that matters, the disk. The Simurgh was drawn on *Welcome*,
*Installing* and *Done* only, in half blocks, and *Done* slid the bird in
from the left.

Saman, 2026-12-10 22:08 to 22:15 +03:30: much more beautiful; remove
*This computer* from the installer; the Simurgh on every step; the screens
where something is typed clean, simple, keyboard-first and attractive.
Then: an installer without precedent, the most distinctive and memorable
of all Linux distributions, still calm, fast and tested. The legend: in
Attar's *Conference of the Birds* thirty birds (*si morgh*) fly to Mount
Qaf and find that together they are the Simurgh. So the bird gathers from
thirty birds as the steps go by, is whole and breathing with the install's
progress by its end, and when the system is installed it flies: a
keyframed take-off, not swapped pictures (an anticipation, three full
wing beats with up, through and down poses, the tail trailing each beat, a
cubic ease on the rise, a banking arc, a trail of gold feathers each with
its own life and gravity, a soft light around the bird, then it leaves at
the top and a small calm mark settles in), in the finest resolution the
console gives, moving by less than a cell so it never jitters. A stopped
install is the other way round: the bird does not fly; it folds its
wings, settles, its gold cools to a dim amber (never red, never
flashing), the feathers still on their way drift down; under it, calmly,
what stopped, what changed on the disk, the log, and the keys. Every frame
deterministic and tested, the frame budget under the 60 ms tick, legible
at 80x25.

The live ISO's console font is Terminus Bold with the glyphs the installer
draws added in place of Cyrillic letters it never shows (`packaging/
console-font/make.py`); fourteen such slots were free. A console font holds
at most 512 glyphs, so sextants (60) and braille (256) cannot be added;
the ten quadrants missing beside the half blocks it already has can.

## Decision

1. **No *This computer* screen.** The flow is *Welcome*, *Keyboard*,
   *Disk*, *How*, *You*, *Time zone*, *Summary*, *Installing*; Esc on
   *Disk* goes back to *Keyboard*. The report is still gathered at start,
   unchanged, and shown only where it acts:
   - a *stop* that blocks any install (legacy BIOS, Secure Boot on) is a
     failed check on *Welcome*, by its name in words, what was found and
     how to clear it; Enter there says what stops the install and does not
     begin it;
   - a *stop* for one disk (it reports failing) is said under that disk
     on *Disk*, which refuses it as before;
   - *notes* are one calm line on *Summary*: the one that matters most for
     the install (Wi-Fi first), and how many more the install log keeps
     when that fits on the line;
   - encryption's own row stays on *How* (ADR 0033);
   - the whole report, and what the hardware table adds for this machine,
     is written to the install log as the install begins (as before), and
     saved with the system (ADR 0025).
   Device paths, kernel modules and PCI ids are never on a screen.
2. **The Simurgh on every screen, gathering.** It is drawn from a 1-bit
   mask of the logo (`packaging/simurgh/cells.py --mask`, 256 pixels wide)
   in quadrant sub-cells (decision 6) at the top of every screen, one size
   on every step (the largest of its widths whose height is at most a third
   of the screen; smaller only on a screen whose card would not fit; none
   where nothing fits, the thread's lit mark standing for it). The bird's
   feathers are thirty bands, from its heart out to the tips of the wing
   and the tail, each about as many feathers as the next (a little smooth
   noise makes the edge between gathered and not a ragged line of
   feathers): the thirty birds. What has not gathered is the bird's rim in
   hairline, so the whole shape is always there to be filled. *Welcome* has
   2 of them home, each step 3 more (*Keyboard* 5, *Disk* 8, *How* 11, *You*
   14, *Time zone* 17, *Summary* 20); the install brings the last ten home
   with its progress, the next one breathing in the rim as it comes. On a
   new step its birds fly in, small birds of five sub-cells beating their
   wings, along an eased curve from either side, three frames apart, and
   each lands as a flash of light on its band (16 frames each). The gold
   carries the light passing over it as before.
3. **A thread instead of the rail.** Over the card a thin line runs
   through the eight steps: gold up to where the install is, drawing itself
   on to the new step as the screen comes (10 frames, eased), a mark at
   each step (done, here, to come), and every step's name under its mark
   where they fit, else the current step's alone.
4. **Clean screens where something is typed.** One rounded card, its
   title typed in two characters a frame as the screen comes, a question as
   its heading and a dim line under it. A typed field is a right-aligned
   label (saffron while it is the one being typed in, dim otherwise), what
   is typed with a blinking caret, and a line under it, gold for the field
   being typed in and hairline for the others; *You* says what the field
   being typed in is for under the fields. The search of *Keyboard* and
   *Time zone* is such a field, with its count at the end of its line. The
   keys are a line under the card, in the middle. Every key, check and
   message is as before.
5. **Done.** After a finished install the Simurgh takes off (50 frames,
   3 s; any key skips): in the crouch (8 frames) the screen empties around
   it and it grows to its full size in the middle of the screen, crouches
   and lifts its wings, the light around it gathering; then three full
   wing beats of 8 frames, the wing a plane hinged on the shoulder seen
   from the side (up as in the logo, through edge-on, down with its
   underside in shadow), the tail turning a little after each beat, each
   beat a small lift on a cubic ease; then it glides up and away on a
   banking arc, faster, until it has left at the top (frame 46). Feathers
   leave the wing's tip, the tail's tips and the plume as it climbs, each
   with its own speed, gravity and life, fading down the gold ramp. Then
   (16 frames) the words and the recovery key settle in and the bird
   returns small and calm at the top, all thirty birds home, the thread
   gold to its end. After a stopped install it lands instead (30 frames,
   1.8 s; any key skips): the wings fold, it settles half a cell, its gold
   cools to ember feather by feather, the birds still on their way drift
   down under it and go; it lies still in ember from then on. Under it,
   from its first frame: the stages with the one that stopped, what
   stopped, what changed on the disk (ADR 0023 decision 8), the full log's
   path and its last lines; R runs the same install again, D puts the
   details away and back, Enter or Esc leaves. Amber, never red.
6. **Quadrants and a gold ramp.** The console font gains the ten quadrant
   glyphs (U+2596 to U+259F) in the free Cyrillic slots, so a cell is two
   by two sub-cells. A sub-cell is sampled six times (two across, three
   down, it is twice as tall as wide) against the pose: each part (body,
   wing, tail) is mapped back to the mask by its own motion, and a sub-cell
   only partly covered is a step darker, so edges are shaded, not stepped.
   Tones are one ramp (hairline, then five golds from dim to light), drawn
   in the console's 16 slots that Simurvan's palette sets (ADR 0069), or in
   RGB where the terminal says it has true colour (`COLORTERM`, not the
   Linux console): there every slot the screens use is drawn as the
   palette's own RGB, and a soft warm light is drawn behind the bird as it
   takes off. Every background stays one of the console's first eight
   slots.
7. **Pure frames.** Every frame of the gathering, the flight and the
   landing is a function of its frame number and what is on the screen:
   nothing waits, holds a key or keeps state. Tests assert the key poses
   (the crouch, each beat's up, through and down, the tail's lag), that
   the climb never comes back down and ends above the top, that the trail
   stays within its bound, that every frame draws inside the screen at
   80x25 and 160x50, is the same every time, and takes under 60 ms (in a
   test build), and the landing's first and last frames.

## Consequences

- One screen fewer to press Enter past; the report still blocks what it
  blocked (a test refuses Secure Boot on at *Welcome* and a failing disk on
  *Disk*), and every word of it is still in the log and on the installed
  system.
- The ISO E2E no longer shoots `installer-2-machine` nor presses Enter past
  it; the refusal test's second shot is `refuse-<scenario>-2-enter`
  (Secure Boot on: still *Welcome*, saying why).
- The console font changes: the shipped fonts are `make.py`'s output again,
  and the installer's characters are all in it (`tests/console_font_test.sh`).
- The wing's beat moves parts of Saman's logo (the wing about the shoulder,
  the tail about its root, the bird turned); the logo itself, its mask and
  its colours are unchanged, and only the installer draws these poses, at
  his request.
- *Done* waits up to 3 s for the flight (any key skips it); it never
  delays the install itself or an unattended install.
