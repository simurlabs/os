# ADR 0326: The lock screen reads a finger

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0325 (the Fingerprint room), ADR 0250 (the lock screen is one field), ADR 0137 (the lock screen's config is the person's), ADR 0324 (every program comes on the medium)

## Context

Saman (2026-12-25): once a finger is set, the lock screen shows a
fingerprint, and only then; a finger the reader does not know turns the
field's edge to the danger colour; the finger unlocks. Approved on the
render sent on 2026-12-25 (21:37), with the ask that nothing be left short.

The lock screen is hyprlock 0.9.7 (the pinned snapshot). It reads a
finger itself, through fprintd over the system bus, beside the password
(`auth:fingerprint`, src/auth/Fingerprint.cpp): it claims fprintd's
default reader, verifies any finger, unlocks on a match, counts a finger
not known as a failed attempt (the field's `fail_color`, `$FAIL`), and
gives up after three. With no reader, or no finger set, fprintd refuses
the claim or the verify and nothing changes. What it says comes in
`$FPRINTPROMPT` (our words while it waits and while a finger is on it;
its own while it retries) and `$FAIL`. It draws text and pictures only,
and a picture cannot take the theme's colour.

## Decision

1. **hyprlock reads the finger** (`auth { fingerprint:enabled = true }`),
   written with the lock screen's words into the theme's file for the
   person (`simurvan_theme::render::for_person`, `HYPRLOCK_FINGERPRINT`),
   beside reduced motion. That file is sourced first by every lock screen
   that follows the theme, the person's own included (ADR 0137), so it
   reaches every installed system at the next theme apply; a
   `fingerprint:enabled = false` of their own later turns it off. The
   render itself stays variables only. While it waits the line under the
   card reads "Type your password, or touch the reader"; while a finger
   is on the reader, "Reading your finger".

2. **The glyph is text, in our own font**: Simurvan Symbols
   (`system/usr/share/simurvan/fonts/simurvan-symbols.ttf`, installed to
   `/usr/share/fonts/simurvan/` by `packaging/stage.sh`), one glyph at
   U+E000, drawn by `packaging/art/make-symbols-font.py` from the shell's
   own fingerprint icon (`shell/components/Icons.js`, its 1.75 stroke made
   an outline). As text it takes the theme's colour and is sharp at every
   scale. The font names the SHA-256 of the icon it was drawn from, and
   the test holds it to the icon as it is, so the two cannot drift.

3. **Only once a finger is set**: the glyph is a label inside the field's
   right end whose text is `lock-fingerprint`, run once as the lock
   screen starts (`cmd[update:0]`). It prints the glyph only when
   `fprintd-list` names a finger set for this person and the font is
   there; no reader, no finger, no fprintd, no font, or a reader that
   does not answer within `SIMURVAN_FPRINT_WAIT` seconds (3) prints
   nothing. The line under the card is `$FPRINTPROMPT`, which hyprlock
   fills only once it is verifying, so it too says nothing without a
   finger set.

4. **A failure says why**: the field's failure words are hyprlock's
   reason (`$FAIL`), in the danger colour, so a finger not known reads
   "Fingerprint did not match", a wrong password hyprlock's or PAM's own
   words (a locked account says so), where the fixed "That password did
   not work" would have named the password for a finger. The edge turns
   the danger colour for both, as before.

5. **The layout**: the glyph at the field's right end (192, -34; over the
   field); the reader's line under the keyboard's foot (-118); Caps Lock
   under that (-142), since both can show at once.

6. **Reaching installed systems**: ADR 0250's skel `hyprlock.conf`,
   untouched, is one of `HYPRLOCK_EARLIER_SKELS` and is replaced once by
   the new one; a changed one stays the person's (and still reads the
   finger, from decision 1, without the glyph). Every version main ever
   held is in the list; ADR 0250's first draft (088ed67b) never reached
   main.

7. **Not here**: a finger for sudo and the polkit card (pam_fprintd)
   changes how a password is asked for in a terminal and in the shell's
   card, which shows nothing of a reader today; it is the next record, its
   card rendered first. hyprlock's own PAM service is left as it is: it
   must not ask for a finger as well (hyprlock reads it itself).

## Consequences

- A person with a finger set unlocks with it; one without sees the lock
  screen exactly as before.
- hyprlock's retry words are its own English ("Could not match
  fingerprint. Try again.", "Finger not centered - try again"); ours are
  the waiting and reading lines.
- Every lock asks fprintd once (`fprintd-list`), bounded by the wait.

Not checked: on a real reader; hyprlock drawing the glyph and the lines on
a real screen (the font, the label and the positions are read from the
files and the font is drawn with FreeType here).

## Tests

- `tests/lock_fingerprint_test.sh` (CI Shell job): `lock-fingerprint` with
  stand-ins (a finger set, none, no reader, a failing list that still
  names one, words around a finger name, no font, a reader that never
  answers, no `USER`, no fprintd); the skel (the glyph label inside the
  field, the reader's line, Caps Lock under it, `$FAIL`); the font read
  with the standard library (U+E000 drawn, inside the em, its family,
  drawn from the icon as it is); where it ships; its programs on the
  medium.
- `simurvan-theme`: `the_lock_screen_file_reads_a_finger`.
- `simurvan-cli`: `an_untouched_one_field_lock_screen_takes_the_fingerprint_once`.
- `tests/package_test.sh`: the font and the program ship, the font a real
  copy.
