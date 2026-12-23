# ADR 0293: The Sound panel: the apps, each once, alive

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0213 (an app's own row), ADR 0288 (the Sound panel, only what is needed), ADR 0290 (hairlines)
- Changes: ADR 0213 (one row per playback stream)
- Changes files: `shell/panels/pages/SoundPage.qml`, `shell/components/VolumeRow.qml`, `shell/services/Sound.js`; tests

## Context

Saman (2026-12-23, 22:57): the Sound panel should be the most beautiful
and minimal of the panels, with creativity; the part for outside sounds
(the browser and the like) should stand on its own, and an app must
never show twice: two Chromium rows is wrong, there is one Chromium.
PipeWire gives one playback stream per tab, per player, per sound a game
opens, and the panel showed a row for each. He approved the proposal at
23:00.

## Decision

1. **Every stream of one app is one row.** Streams are grouped by the
   name a person sees, `application.name` (case aside), else
   `application.process.binary`, else the node's name (`Sound.appKey`), so
   two tabs of one browser, or a player that opens a second stream, are
   one row, and two rows never carry the same name.
2. **One slider for the app.** It shows the loudest of its streams
   (`Sound.groupLevel`); moving it sets every stream (and unmutes them);
   M or the icon mutes them all, or brings them all back.
3. **What it plays, once.** After the name, the first thing it plays and
   how many more: "YouTube +1" (`Sound.appDetail`).
4. **The apps stand apart**: a hairline parts them from the output and
   the microphone. With nothing playing there is no apps part at all.
5. **Alive.** Each app's own sound, measured from its streams only while
   the panel is open, is a soft glow that swells round its level and
   settles when it is quiet, and the knob's halo breathes with it; a
   glance says which app is making the sound. With reduced motion the
   glow only shows the level, with no fall (`Sound.pulseStep`).
6. **A muted app steps back**: drawn quieter at once, and moved after the
   apps that sound when the panel next opens or the apps change (Review).
   A row keeps the keyboard when it moves (it is followed by what it is,
   not where it was).
7. The summary a screen reader hears counts apps, not streams.
8. **The wave is the microphone test's alone** (Saman, 23:08 and 23:15).
   Nothing under the level shows the output any more (it is no longer
   measured). T, anywhere in the panel, starts the test (T again stops it;
   it ends by itself after ten seconds): the microphone's own row opens
   down and, under its slider, your voice draws the last two seconds as a
   wave every 50 ms, flat while the microphone is muted. Beside its name the
   row says what it hears (`Sound.micVerdict`, from the raw peaks of those
   two seconds): "Say something" until a voice reaches -40 dB, "Sounds
   good" in green, "Too loud" in amber when a peak reaches -1 dB where it
   would clip, or "Microphone is muted". The row no longer repeats it as
   cells.

## Review (#347)

- **A row is never made again under the hand.** Grouping reads each
  stream's mute once, when the apps change (one starts or stops) or the
  panel opens, and is not bound to it; so muting, unmuting or dragging a
  muted app's slider keeps its row (and its drag). A muted app moves after
  the others the next time the panel opens or the apps change.
- **What an app plays is read live** on its row, so a new song or tab
  title shows at once.
- **Any app name groups**: the grouping has no inherited keys, so an app
  called Constructor or `__proto__` is one row like any other.

## Consequences

- The output's own peak monitor is gone. One peak monitor per stream of each app, only while the panel is open
  and the app is not muted; nothing runs when the panel is closed. No
  speed claim is made.
- Tests: `tests/shell_sound_test.sh`, `tests/shell_logic_test.sh`
  (`appKey`, `groupApps`, `appDetail`, `groupLevel`, `pulseStep`).
