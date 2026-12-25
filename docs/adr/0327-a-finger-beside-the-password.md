# ADR 0327: A finger beside the password

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0323 (an administrator's password, asked for by the shell), ADR 0326 (the lock screen reads a finger), ADR 0325 (the Fingerprint room), ADR 0015 (Simurvan's build of Quickshell)

## Context

Saman (2026-12-26 00:30), on the render of the polkit card reading a
finger first: someone who does not want the finger should type the
password at once; both ready together, whichever comes first wins, never
the finger forced first with the password only after it gives up. Asked
for the principled, engineered way (00:32).

A PAM stack runs one module at a time. pam_fprintd(8), LIMITATIONS: "it is
not possible for pam_fprintd to allow authentication through passwords and
fingerprints at the same time. It is up to the application using the PAM
services to implement separate PAM processes", as login managers do. The
lock screen already does (hyprlock reads fprintd itself, ADR 0326). The
polkit card is Quickshell's `AuthFlow` (ADR 0323), one PAM conversation
(one polkit-agent-helper) per request. A PAM module that asks for both at
once (pam-fprint-grosshack) exists, but is unmaintained since 2022-07 and
its README warns of possible security flaws.

pam_fprintd, when it cannot claim the reader (another conversation holds
it), returns PAM_AUTHINFO_UNAVAIL at once and says nothing (fprintd
1.94.5, pam/pam_fprintd.c, `claim_device`), so the stack goes on to the
password.

## Decision

1. **Two conversations for one request, the first to succeed wins**:
   Simurvan's Quickshell carries one patch
   (`packaging/quickshell/side-by-side.patch`, pkgrel 1.3). `AuthFlow`
   starts a first conversation, the probe. If its first word is a message
   (pam_fprintd asking for a finger) rather than a question, it is the
   reader, and a second conversation is started for the password; holding
   the reader, the first makes the second's pam_fprintd step aside, so the
   second asks for the password at once. Whichever succeeds completes the
   request, after the other is cancelled. A wrong password starts a new
   password conversation; the reader keeps reading. If the probe's first
   word is a question, there is no reader: one conversation, as before.
2. **A reader that gives up**: its stack then asks for a password; it is
   cancelled. If it never said an error (it timed out quietly, after
   pam_fprintd's 30 s), a new probe reads again, at most four probes for a
   request (about two minutes); if it said one (a finger not known too
   often), the reader has stopped. A probe that finds no reader any more
   is cancelled, and the reader has stopped too. Never two readers. A
   wrong password after the reader stopped starts a probe for the
   password; if it finds the reader free again it reads, and the password
   gets a conversation of its own beside it (Greptile on #384). Until the
   request is granted or cancelled, some conversation will always ask for
   the password; a cancel ends the request even between two
   conversations. An error before anything else is PAM saying why it
   refuses, never a reader; a conversation refused before it asks anything
   is started once more, and when that is refused too the request is
   refused (`Refused`, `AuthFlow.isRefused`: PAM's words stay on the card
   in place of any old "That password did not work", Allow is off, nothing
   more starts), so a locked account never makes the agent spin and never
   asks for a retry it cannot take (Greptile on #384).
3. **The plan is its own code**: which conversation to start, cancel or
   finish is `sidebyside.hpp`, the standard library only; `AuthFlow` only
   carries it out with polkit sessions and keeps its properties. The
   password's conversation fills the properties it always did
   (`isResponseRequired`, `supplementaryMessage`, `failed`); the reader's
   fills new ones: `readerActive`, `readerMessage`, `readerIsError`,
   `readerStopped`.
4. **polkit's PAM stack reads a finger first** (`/etc/pam.d/polkit-1`,
   ours; polkit's own is `/usr/lib/pam.d/polkit-1`, which an /etc file of
   the same name replaces, so no package file is touched): a lock check
   (`requisite pam_faillock.so preauth`: a locked account is refused at
   once, before the reader as before the password, Greptile on #384), `-auth sufficient pam_fprintd.so` (steps aside
   without a reader, a finger set or the module), then polkit's own stack.
   Kept on upgrade (`backup`). Another agent (hyprpolkitagent, which
   stands in when the shell draws nothing; pkttyagent) runs it once: the
   finger first, up to 30 s, then the password.
5. **The card** (`PolkitAsk.qml`): the password field is always there and
   ready. With a reader, its glyph sits in the field beside the keyboard
   layout (typed text stops short of both: `Field.endInset`, Greptile on
   #384), breathing in the accent while it waits (still with reduced
   motion), and the line under the field says "Type your password, or
   touch the reader". A finger not known turns the glyph, the field's edge
   and the line the danger colour ("Not recognised. Touch the reader
   again, or type your password"), held two seconds, since pam_fprintd
   asks again at once. pam_fprintd's other words (a poor read, too quick,
   off centre, lift) are ours too, each still offering the password; a
   reader that stopped says "The reader stopped. Type your password".
   `PolkitAsk.reader` maps them, tested alone.
6. **sudo in a terminal stays as it is**: a terminal is one conversation,
   so the finger would come first and hold the password back, and the
   usual way round it (an empty password to reach the reader) counts as a
   wrong password with pam_faillock (three lock the account). `run0` asks
   through polkit, so in the desktop it gets the card, finger and password
   together.

## Consequences

- A person with a finger set answers any polkit request with either, from
  the first moment; without one, nothing changes.
- Two polkit-agent-helper processes run for a request while a reader
  reads.
- Quickshell is built from its v0.3.2 tag in git, not the forge's archive:
  the forge made that archive again (another top directory, another sum),
  which stopped the aarch64 build; the tag's commit never changes, and its
  sum is makepkg's for a tag.
- The patch is Simurvan's to carry on each Quickshell update; its plan is
  tested on its own, the rest is checked by compiling the build.
- Not checked: a real reader and polkitd (the sandbox has neither); the
  patched Quickshell was built with the polkit service on, and the card
  rendered from a stand-in flow.

## Tests

- `tests/quickshell_side_by_side_test.sh` (CI Shell job): the plan taken
  out of the patch and built with the standard library; every way a
  request goes (no reader; a reader and a password; the finger first; the
  password first; a wrong password beside a reader; a reader timing out
  again and again, bounded; a finger not known too often; a reader's
  stack failing; the device gone; cancel; another identity; a stray
  message never a second reader; a wrong password after the reader
  stopped; a locked account, refused twice before asking; 20,000
  random orders of events, with the password always
  reachable, never two readers and nothing left running); the patch is the PKGBUILD's, by its
  sum, applied in `prepare()`, touches the polkit service only, and gives
  QML the reader.
- `tests/polkit_fingerprint_test.sh`: the PAM stack, line by line; kept on
  upgrade; sudo untouched.
- `tests/shell_logic_test.sh`: `PolkitAsk.reader` for each of
  pam_fprintd's words, and the card's wiring (the field always there, the
  glyph's breathing, the held danger colour, the field's edge).
- `tests/package_test.sh`: the PAM file ships.
