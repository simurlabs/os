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
gives up after the fourth. With no reader, or no finger set, fprintd refuses
the claim or the verify and nothing changes. What it says comes in
`$FPRINTPROMPT` (our words while it waits and while a finger is on it;
its own while it retries) and `$FAIL`. It draws text and pictures only,
and a picture cannot take the theme's colour.

## Decision

1. **hyprlock reads the finger, when one is set and fprintd answers**
   (`auth { fingerprint:enabled = true }`, with our words for waiting and
   reading). hyprlock 0.9.7 asks fprintd for its reader synchronously on
   its main loop (`GetDefaultDevice`, and `VerifyStop` and `Release`), so
   a fprintd that does not answer would hold the password field until the
   bus gives up (CodeRabbit on #383). So it is never on by default: the
   lock screen's guard (`lock --guard`) asks once, before the first start
   of each lock screen, `lock-fingerprint ready`: fprintd must answer
   within `SIMURVAN_FPRINT_WAIT` seconds (2, inside the 3 s Sleep gives
   the lock screen to come up) naming a finger set for this person. Only
   then is hyprlock started on a copy of the person's lock screen
   (`$XDG_RUNTIME_DIR/simurvan/hyprlock-<mode>.conf`; theirs is never
   written) with the fingerprint before it, so an `auth` block of their
   own, later, still wins; the copy's relative `source` lines made
   absolute, as the software copy's always were (ADR 0243, which this
   copy now is too, with the blur off). Everyone without a finger set,
   or whose fprintd does not answer in time, gets their file as it is.
   A fprintd that stops answering during the lock is the remaining case;
   the password still unlocks once the bus gives up.

2. **The glyph is text, in our own font**: Simurvan Symbols
   (`system/usr/share/simurvan/fonts/simurvan-symbols.ttf`, installed to
   `/usr/share/fonts/simurvan/` by `packaging/stage.sh`), one glyph at
   U+E000, drawn by `packaging/art/make-symbols-font.py` from the shell's
   own fingerprint icon (`shell/components/Icons.js`, its 1.75 stroke made
   an outline). As text it takes the theme's colour and is sharp at every
   scale. The font names the SHA-256 of the icon it was drawn from, and
   the test holds it to the icon as it is, so the two cannot drift.

3. **Only once a finger is set**: the guard tells hyprlock, and so its
   labels, `SIMURVAN_LOCK_FINGERPRINT=1`. The glyph is a label inside the
   field's right end, `lock-fingerprint glyph`, run once as the lock
   screen starts; it prints the glyph only when that is set and the font
   is there (never a box), and asks fprintd nothing more.

4. **The line under the card says what the reader is doing**:
   `lock-fingerprint line "$FPRINTPROMPT" "$FPRINTFAIL"`, written again
   each time hyprlock's words change (`cmd[update:0:1]`). It says ours for
   each of hyprlock 0.9.7's (a finger not known: "Not recognised. Touch
   the reader again, or type your password"; too quick, off centre, lift
   and again), and once hyprlock has stopped reading (too many fingers
   not known, the reader gone, an error) that it stopped and to type the
   password, where hyprlock's own prompt kept its last "Try again"
   (CodeRabbit on #383). Words it does not know pass as they are. Only
   hyprlock's fixed words and ours reach that command line.

5. **A failure says why**: the field's failure words are hyprlock's
   reason (`$FAIL`), in the danger colour, so a finger not known reads
   "Fingerprint did not match", a wrong password hyprlock's or PAM's own
   words (a locked account says so), where the fixed "That password did
   not work" would have named the password for a finger. The edge turns
   the danger colour for both, as before.

6. **The layout**: the glyph at the field's right end (192, -34; over the
   field); the reader's line under the keyboard's foot (-118); Caps Lock
   under that (-142), since both can show at once.

7. **Reaching installed systems**: ADR 0250's skel `hyprlock.conf`,
   untouched, is one of `HYPRLOCK_EARLIER_SKELS` and is replaced once by
   the new one; a changed one stays the person's (and still reads the
   finger, from decision 1, without the glyph or our line). Every version main ever
   held is in the list; ADR 0250's first draft (088ed67b) never reached
   main.

8. **Not here**: a finger for sudo and the polkit card (pam_fprintd)
   changes how a password is asked for in a terminal and in the shell's
   card, which shows nothing of a reader today; it is the next record, its
   card rendered first. hyprlock's own PAM service is left as it is: it
   must not ask for a finger as well (hyprlock reads it itself).

## Consequences

- A person with a finger set unlocks with it; one without sees the lock
  screen exactly as before.
- The field's failure words are hyprlock's own English ("Fingerprint did
  not match"); the line under the card is ours.
- Every lock asks fprintd once (`fprintd-list`), bounded by the wait; a
  hyprlock started by hand (not through `lock`) reads no finger.

Not checked: on a real reader; hyprlock drawing the glyph and the lines on
a real screen (the font, the label and the positions are read from the
files and the font is drawn with FreeType here).

## Tests

- `tests/lock_fingerprint_test.sh` (CI Shell job): `lock-fingerprint
  ready` with stand-ins (a finger set, two, none, no reader, a failing
  list that still names one, words around a finger name, a reader that
  never answers, bounded by the wait, no `USER`, no fprintd); `glyph`
  (only when the lock screen reads a finger, never without its font,
  fprintd not asked again); `line` (each of hyprlock 0.9.7's words, the
  three ways it stops, unknown words); the skel (the glyph label inside
  the field, the line, Caps Lock under it, `$FAIL`); the font read with
  the standard library, its checks counted and required to reach their
  end (Greptile on #383); where it ships; its programs on the medium.
- `tests/lock_test.sh`: no finger set, their file as it is and nothing
  told; a finger set, a copy with the fingerprint first and their own
  `auth` after it, sources absolute, `SIMURVAN_LOCK_FINGERPRINT=1`, their
  file untouched; fprintd asked once for a lock screen started twice; in
  software one copy with no blur and the fingerprint.
- `simurvan-cli`: `an_untouched_one_field_lock_screen_takes_the_fingerprint_once`.
- `tests/package_test.sh`: the font and the program ship, the font a real
  copy.
