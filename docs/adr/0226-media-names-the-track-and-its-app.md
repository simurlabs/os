# ADR 0226: Media names the track and its app

- Status: proposed (2026-12-17)
- Builds on: ADR 0190 (media in the shell), ADR 0209 (Media, quiet and whole)
- Changes: ADR 0209 (the large line said "Playing" or "Paused"; a 120 px cover above the buttons; a Segmented choice of players)

## Context

The Media panel (ADR 0209) opened on "Playing" or "Paused" in large type,
which the play button and the bar already say, and named the track only in
smaller type beside a 120 px cover. The app playing was a word under the
summary, the cover did not show it, and the choice between players was a
Segmented row of names with no sign of which one plays. The panel could
not change a player's own volume, shuffle or repeat, said only how long
the track is (not how long is left), and seeking was a click, never a
drag. Saman asked for it compact, beautiful and like the other panels of
the Simurvan desktop shell, and chose each change below on 2026-12-17.

## Decision

1. The answer first is the track: its title is the large line (24 px times
   the text scale, DemiBold, at most two lines, elided). The line under it
   says "artist · app" in the muted colour, or whichever of the two there
   is. With nothing playing the large line says "Nothing playing" and the
   line under it the existing hint. The short "✓ Paused", "✓ Next" answer
   to a key still takes that second line for 1.8 s. Playing or paused is
   said by the play button and the bar.
2. The cover is 164 px square at the left; the title, its line and the
   three buttons stand at its right, the buttons at the cover's foot, so
   the panel stays compact. The player's app icon sits on the cover's
   corner as a 20 px badge on a raised backing with the theme's control
   radius, drawn by `AppMark` from the player's `desktopEntry` (desktop
   entry, then icon theme), else the music line icon. Without art the
   cover shows the music line icon.
3. More than one player: a chip each, above the cover, with its app's icon,
   its name and a small dot while it plays; the chosen one is filled with
   the accent, as the do not disturb chips (ADR 0225). A click, or Left and
   Right on the row, sets `Media.chosen`. One player: no chips.
4. This player's own volume (MPRIS `Volume`, 0..1) is a compact row with a
   percentage when the player has it (`volumeSupported`); ↑ and ↓ move it
   by 5%, kept inside 0..1. A shuffle chip (S) shows only when
   `shuffleSupported`, a repeat chip (R) only when `loopSupported`; repeat
   turns None, Playlist, Track and back (`MprisLoopState`). Every call that
   drives the player also needs `canControl` and returns quietly without
   it, so a player that lacks a feature is never asked for it.
5. Time: elapsed at the left, the time left at the right as "−m:ss" (a true
   minus). Where the player can seek, a press or drag on the line moves a
   mark and the player seeks on release; 0 to 9 jump to 0% to 90% of the
   track. The 1 s position timer runs only while the page is open (it is
   loaded only then) and the player plays.
6. The keys at the foot name only what the player can do now: Space,
   ←→, Shift+←→ and 0–9 where it seeks, ↑↓ where it has a volume, S and R
   where it shuffles and repeats, Esc.
7. What can be plain is plain: `shell/services/MediaLogic.js` (headline,
   line under it, time left, jump, volume step, repeat order, where a press
   lands, chips or not, the keys at the foot), run by the test with node.

## Consequences

- The bar's media cell is unchanged; `Media.title`, `artist` and `playing`
  keep their meaning.
- A player that sends no desktop entry is matched by its name
  (`DesktopEntries.heuristicLookup`); one that matches nothing shows the
  music line icon on its badge and chip.
- MPRIS volume is the player's own, not the system's: the Sound panel still
  sets the app's level in PipeWire, and the two multiply.
- The ADR 0209 check for a 120 px cover now wants 164 px; the checks that
  read "Nothing playing" and "Seek" read them from `MediaLogic.js` too.
- Not verified with real players (a browser, a music app), on a real
  compositor session, with real hardware or with real keyboard and pointer
  input; the previews use stand-in MPRIS players under a headless session.

## Tests

`tests/shell_media_test.sh` gains 21 ADR 0226 checks (35 in all; the 21
fail on the commit before): the title as the headline, "artist · app", the
time left, the 0–9 jump, the volume step and its limits, the repeat order,
chips only for more than one player, the `*Supported` and `canControl`
guards on every call, the drag to seek, the keys at the foot, the line
icons and this record.
