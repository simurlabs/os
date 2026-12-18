# ADR 0213: Sound says where it plays first, shows the sound live, and who listens

- Status: proposed (2026-12-17)
- Builds on: ADR 0198 (the Sound panel), ADR 0200 (how panels answer a person), ADR 0211 (Wi-Fi in words), ADR 0212 (Bluetooth cards)

## Context

Saman (2026-12-17) asked for the panels to be redesigned one by one in
the draft PR that prepares the desktop shell, Sound after Bluetooth. The
panel opened on a row called Speakers even when headphones played; where
the sound went was a quiet word after it; the devices were a long list
under the rows, each saying Output or Input; nothing showed whether sound
was flowing; nothing said which app was listening to the microphone; and
every app looked the same.

## Decision

1. A switch by the title turns all sound off and on: off mutes the
   output, on plays again at the level it had (Saman, 2026-12-17).
2. The answer first: the device the sound plays on, in large type, and
   under it the level and how many apps play ("62% · 2 apps playing"),
   or "Muted. M turns it back on." in the warning colour.
3. When an app listens to the microphone, one line in the warning colour
   says which ("Microphone in use by Zoom"; two by name, more counted).
4. The devices to play on and to listen with are chips, "Plays on" and
   "Listens with", each shown only when there is a choice. The one in use
   has the accent edge; Enter or a click moves the sound there; Left and
   Right walk the chips. Monitors are not offered as microphones.
5. The output row is named for what it is: Headphones, Speakers or
   Display, from the device's form factor or name.
6. The output row shows its live level as twelve cells on a decibel scale
   from -50 dB while the panel is open (`PwNodePeakMonitor`).
7. The microphone is measured only when asked: T on its row lights its
   cells with the voice for ten seconds ("Say something"), then stops. The
   shell never listens to the microphone unasked.
8. Each app's row shows the app's own icon and what it plays (its
   `media.name`).
9. The words and their rules live in `shell/services/Sound.js`, plain
   functions tested without Quickshell or PipeWire.

## Consequences

- The panel answers "where is my sound, is it playing, who hears me" at a
  glance, and the device list no longer doubles the panel's height.
- Measuring the output costs a small capture stream while the panel is
  open; the microphone test shows in the microphone indicator while it
  runs, which is honest.
- `tests/shell_sound_test.sh` and `tests/shell_logic_test.sh` hold it;
  three earlier expectations changed (Speakers as the fixed title, the
  device list with a check, devices shown when more than two).
- Not checked on real hardware; previews use PipeWire with sample devices.
  The microphone test and switching by keyboard were not tried in the
  preview (no keyboard there).
