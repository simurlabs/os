# ADR 0325: The Fingerprint room

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0251 (the Themes room), ADR 0195 and 0245 (the menu and its groups), ADR 0323 (the shell's polkit card), ADR 0324 (every program comes on the medium)

## Context

Saman (2026-12-25): set the fingerprint up first, and make setting it
beautiful, first-class and pure; the lock screen shows a fingerprint only
once one is really set. Its place is the menu's System group
(Fingerprint). It is the whole screen over the desktop, like the Themes
room, with soft, pleasing motion for the room and for the print itself.
The print must look like a real finger's, its middle natural, and it
lights the way a phone's does: the side of the finger laid on the reader
lights that side of the print. Once it is all read, Set, and Read again
beside it. Every package it needs is on the medium.

Approved on renders sent on 2026-12-25 (18:15 to 18:38).

## Decision

1. **fprintd comes on the medium**: in `BASE_TOOLS`
   (`crates/simurvan-system/src/baseline.rs`); `fprintd-enroll`,
   `fprintd-list` and `fprintd-delete` are rows of
   `packaging/programs.tsv` (ADR 0324). libfprint, which drives the
   readers, comes with it.

2. **The menu's System group has Fingerprint** (`shell:fingerprint` in
   `actions.json`, `when: "fingerprint"`), shown only when fprintd has a
   reader: `Fingerprint.hasReader`, from the Manager's
   `GetDefaultDevice` over the system bus at start (which starts fprintd
   by D-Bus activation). A machine with no reader has no entry.

3. **The room** (`shell/launcher/FingerprintRoom.qml`), made once per
   screen and shown on the focused one, as the Themes room: an Overlay
   layer over the whole screen, the desktop in view under a veil (0.78 of
   the base colour dark, 0.72 light, darker than the Themes room's so the
   print's light carries), the keyboard taken only while it is open. One
   column in the middle: the print with a soft glow under it, two lines
   of words, and the buttons; on a short screen the print is drawn smaller
   (down to 0.55) so the column fits. Another surface opening closes it,
   as for the Themes room.

4. **The print** (`shell/components/FingerprintPrint.js`, written by
   `packaging/art/make-fingerprint.py`, held to it by the test): a whorl
   as a real finger's ridges run, from an orientation field with two
   cores and two deltas, its ridges evenly spaced lines along that field
   inside the fingertip's oval; the middle is one short S between the two
   cores, with no tiny rings. The ridges are cut into five parts of the
   finger: the middle, the tip, the right, the lower half, the left, with
   curved edges between them. Drawn faint at first; each part read is
   drawn in the theme's accent (it fades in); the part to lay next
   breathes softly between a third and two thirds; after a touch that was
   not used it breathes in the danger colour. The glow grows with the
   parts read.

5. **Reading** (`shell/services/Fingerprint.qml`, logic in
   `Fingerprint.js`): `fprintd-enroll -f FINGER`, its lines read as they
   come. The reader's stages (`num-enroll-stages`, ten when it does not
   say) are shared out over the five parts; the last part ends with the
   last stage, so the print is whole exactly when fprintd says the
   enrolment is complete. The words say which part to lay next and how
   ("Now its left side", "Roll your finger a little and press its left
   side on the reader"); a touch not used says what to change for that
   part ("Lay its left side in the middle of the reader"). fprintd does
   not say which part of the finger a touch read, so the room asks for
   each part and lights the part it asked for when the reader takes the
   touch.

6. **One state, and steps between them** (`step()` in
   `Fingerprint.js`, pure, tested case by case): the room is closed,
   starting, reading, retry, read (the print complete and saved by
   fprintd), removing (fprintd-delete runs; what follows is read again,
   leave or hidden), kept (taking it away failed) or failed (the reading
   ended without a print). Every event (open, a line, the reader's end,
   Set, Read again, Esc, another surface, the removal's result) goes
   through `step()`, which returns the next state and the only actions to
   run; the service holds nothing else. So no two actions cross: Set is
   refused while a print is being taken away, a reading never starts with
   the room closed, and a new fprintd-enroll starts only after the one
   before has ended (Graphite and Greptile on #382).

   fprintd's own rules are kept (CodeRabbit on #382). Enrolling a finger
   first deletes the print that finger has (fprintd 1.94.5,
   `fprint_device_enroll_start`), so the room chooses the finger only from
   a list fprintd-list gives as it opens, never an older one, and a list
   that fails starts nothing ("The prints set could not be read", Read
   again asks once more); every finger set starts nothing either. And a
   print can be saved before its last line reaches the room, so a reading
   that ends without "completed", or is stopped by Esc or another surface,
   is checked against the list once fprintd-enroll has ended: a print found
   is read (Set or Read again) or, when leaving, taken away; with the list
   unanswered, whatever may be there is taken away. The room's buttons
   never keep the keyboard, so Enter is always Set and R always Read again.

   **Set and Read again**: once fprintd says the print is complete the two
   buttons show side by side (Enter sets, R reads again). Set keeps the
   print and closes the room. Read again takes the print just made away
   (`fprintd-delete USER -f FINGER`) and, once it is gone, reads the same
   finger from the start. Leaving before Set keeps nothing: a reading
   under way stops; a print read but not set is taken away, the room
   staying open ("Taking the print away") until it is gone. A removal
   fprintd refuses (a password declined, the reader gone) is never
   silent: the room says the print is still kept, with Read again and Set;
   when another surface had closed the room, a notification says so and
   names the command that removes it. After a reader that stopped, Read
   again alone.

   **Reduced motion** (`SIMURVAN_REDUCED_MOTION=1`): nothing moves; the
   parts change at once and the part to lay next holds a steady half
   light (Greptile on #382).

7. **The finger**: the first of fprintd's ten not yet set, the right
   index finger first; its name said as a person says it ("Right index
   finger").

8. **The password**: fprintd asks polkit when its policy wants the
   person's password for enrolling or deleting; the shell's own card
   asks (ADR 0323).

## Not in this decision

- The lock screen's fingerprint glyph and the fingerprint as a way to
  unlock, sudo and polkit: the next ADR, once a print can be set. The
  glyph shows only when `fprintd-list` names a finger for the person.
- Listing and removing the fingers set, and choosing which finger to add:
  the room adds the next finger; the list follows with the lock screen.

## Consequences

- A machine with a reader sets a fingerprint from the menu without a
  network; one without sees nothing of it.
- Not checked on a real reader in this ADR: the stages and the retry
  words come from fprintd 1.94.5's documented results; the previews use
  a stand-in fprintd-enroll that prints them.
