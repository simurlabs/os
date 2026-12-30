# ADR 0372: The menu flat and bare, and the pointer moves the one cursor

- Status: proposed (2026-12-30; Saman: "the whole menu clean, transparent, matte and flat; no greeting and no date; icons bare, larger and sharp, no tile behind them; hover right with the keyboard")
- Date: 2026-12-30
- Builds on: ADR 0188 (the menu), ADR 0245 (the shell's own look), ADR 0255 (where the keys are in the menu), ADR 0346 (one light at a time), ADR 0371 (flat unless rounded)
- Changes: `shell/services/Ui.qml` (`realMove`), `shell/launcher/Launcher.qml` (the head, `pointHome`, `pointAt`, `leaveRail`, the list's one light), `shell/components/AppTile.qml`, `shell/components/LiveTile.qml`, `shell/services/MenuText.js` (`greeting` gone), `shell/services/Clock.qml` (`dayEn` gone), `tests/shell_menu_bare_test.sh` (new), `.github/workflows/ci.yml`

## Context

The menu opened on a large "Good afternoon" and the day under it, 176 px
of words before the search field. Each app sat on a raised, rounded well
that drew more than the app's own icon did, and the live tiles carried a
round accent well behind theirs. The light followed the keys or the
pointer (ADR 0346) but the cursor did not: after pointing at a tile,
Enter opened the one the keys had chosen earlier, and the arrows went on
from there; a live tile chosen by the keys stayed lit beside the one the
pointer lit.

## Decision

1. **The head is the search field.** No greeting, no date, no tab name
   (the strip of tabs already says where you are): the head is 96 px on
   every tab, so the room under it grows by 80 px and nothing moves when
   the tab changes.
2. **An app is its own icon.** No well behind it: the icon at 78 % of its
   room (was 58 %), whole pixels, from the icon theme (SVG where the
   theme has one), its name under it. The tile is lit as a whole, flat
   (square; round only with Rounded corners, ADR 0371).
3. **A live tile is drawn by a hairline**, its icon bare at 22 px (accent
   while on), lit by the same glass.
4. **One light, one cursor.** A real pointer move (ADR 0346's
   `Ui.pointerMoved`) is said once a frame, after every hover handler has
   seen it (`Ui.realMove`, deferred with `Qt.callLater`); the tile or row
   under the pointer, and only it (its listener is enabled while it is
   hovered), becomes the chosen one (`pointHome`, `pointAt`), also on a
   move inside it after the keys chose another. A tile or row sliding
   under a still pointer is never chosen. Enter opens what is lit and the
   arrows go on from it; while the keys have the light the pointer moves
   nothing; a section header is never chosen. Leaving the strip of tabs
   with the pointer takes the keys with it (`leaveRail`), so Enter opens
   what is lit, not the tab that had the focus. The light is only on the
   chosen item: `selected && (Ui.keysShown || hovered)` on tiles, and in
   the lists the one highlight on the chosen row, no second hover fill.
   A result's icon stands bare too.

## Consequences

- The menu reads at a glance: the field, the apps, the system.
- Nothing per frame was added: two property writes on a hover change.
- `tests/shell_menu_bare_test.sh` holds the head, the bare icons, the one
  light and the pointer's cursor.

## Note: every light a closed box (2026-12-30, Saman on a real screen)

At 125 % the hover's side edges were missing: a row's light (`Feel`,
`GlideGlass`) stands `Theme.rowBleed` out from the row, and the menu's
pages gave it no room (their list had no bleed), so the menu's clip cut
its upright edges; the results highlight sat exactly on its list's clip, and the first live tile, fitted to
the room's full width and centred on half a pixel, lost its left
hairline. The menu's pages now give a row's light its room (`bleed: Theme.rowBleed`, as Wi-Fi's list does), each light is drawn a pixel inside its row or tile, the
live tiles fit with 2 px to spare on each side, and their row sits on a
whole pixel. `tests/shell_closed_edges_test.sh` holds it in the files and
runs the tiles' fit over every room; `tests/closed_edges_drawn_test.sh`
lays the real list, rows and glass out under Qt in a clip on a fractional
pixel and checks the glass stays inside (and that it would not without
the room).

The same room is given to every list whose rows light, inside a page or
a panel (Keyboard's languages, Bluetooth's nearby devices, the
notifications, Wi-Fi): `bleed: Theme.rowBleed` with its sides pulled out
as far, so the rows stay where they were; `shell_closed_edges_test.sh`
checks each such list in the tree. The list's glass, with reduced motion,
is simply shown (an opacity animator of no length could leave it unseen).
The drawn test grabs the frame with the glass's edge drawn opaque and
requires all four edges in it, and the sides missing without the room.
