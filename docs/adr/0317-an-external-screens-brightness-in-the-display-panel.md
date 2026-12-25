# ADR 0317: An external screen's brightness in the Display panel

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0314 (`simurvan monitors brightness`, DDC/CI on the connector's own bus), ADR 0254 and 0287 (the Display panel), ADR 0313 (every panel opens within 100 ms)
- Changes files: `shell/services/ScreenLight.js` (new), `shell/services/ScreenLights.qml` (new), `shell/panels/pages/DisplayPage.qml`; tests `tests/shell_logic_test.sh`, `tests/shell_display_test.sh`

## Context

ADR 0314 gave the command; the Display panel still had no way to set a
screen on a cable. The brightness row at the top is the built-in
screen's backlight. The design chosen (Saman, 2026-12-25, option B of
the render): the chosen external screen's own Brightness row, in that
screen's own section, under "Use this screen".

A DDC exchange is slow next to a panel: tens of milliseconds a read or a
write, seconds for a screen that sleeps, and a screen given many writes
in a row answers late or stops answering until it is replugged. A slider
moves 60 times a second.

## Decision

1. **Asked only for an external screen that is on** (`ScreenLight.asks`:
   not `internal`, not disabled). Read once per screen while the panel is
   open, after the panel is drawn (`Qt.callLater` once the screens are
   listed and when another screen is chosen), never in its open
   (ADR 0313). One read at a time.
2. **The row shows only once the screen said its level.** The reply is
   read strictly (`ScreenLight.levelOf`: the screen asked, a whole
   percent 0..100). Exit 2 (no DDC channel, no brightness feature) hides
   the row for that screen while the panel is open; any other failure
   hides it too and is asked again the next time the panel opens. No row
   ever shows a level the screen did not give.
3. **Writes are paced** (`ScreenLight.plan`, a pure reducer): one write at
   a time, at most one start per 200 ms, and the last value asked is
   always written, so a drag ends where the hand let go. Each screen
   keeps its own last value, in the order the screens were moved, so a
   move on one screen never takes another's away (Greptile on #374). The
   writer is a service (`ScreenLights`), not the page, which is unloaded
   when the panel closes: a value let go just before closing is still
   written (Greptile on #374). A second of
   dragging is at most 5 writes. The value shown follows the hand at
   once; a reply read while a write for that screen waits or runs is not
   shown over it (`ScreenLight.takesRead`).
4. **A refused write reads the screen again**, once nothing more for that
   screen waits or runs (`settled`); a read whose reply comes while a
   write for it waits or runs is asked again then, so the row never stays
   hidden after a refusal (Greptile on #374). The row then shows what the
   screen says, or hides when it no longer answers.
5. 0 % is allowed: an external screen's lowest level still lights it (no
   floor as for a backlight, ADR 0306).

## Not done

- The bar and the brightness keys stay the built-in screen's.
- No right-to-left variant for this row (Saman, 2026-12-25).

## Tests

`tests/shell_logic_test.sh` (node, against `ScreenLight.js`): which
screens are asked; the reply read strictly (another screen, 101, 6.5,
`VCP 10 ERR`, nothing); exit 2 against another failure; the pacing (the
first move at once, none while one runs, the gap after a write, only the
last value, nothing after the hand stops, a second of moves every 10 ms
is 4 or 5 writes, values held to 0..100); a read not shown over a write.
`tests/shell_display_test.sh`: the row sits in the screen's section after
"Use this screen", shows only on a level, the read waits for the list,
and writes go through `ScreenLight.plan`. Previews at scale 1 and 2, dark
and light, with a stand-in `simurvan` that answers for `DP-*` and exits 2
for the built-in screen.

Not checked: a real screen over DDC/CI; a screen that sleeps while the
panel is open; a dock or an MST hub.
