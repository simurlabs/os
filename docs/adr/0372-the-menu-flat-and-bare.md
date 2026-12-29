# ADR 0372: The menu flat and bare, and the pointer moves the one cursor

- Status: proposed (2026-12-30; Saman: "the whole menu clean, transparent, matte and flat; no greeting and no date; icons bare, larger and sharp, no tile behind them; hover right with the keyboard")
- Date: 2026-12-30
- Builds on: ADR 0188 (the menu), ADR 0245 (the shell's own look), ADR 0255 (where the keys are in the menu), ADR 0346 (one light at a time), ADR 0371 (flat unless rounded)
- Changes: `shell/launcher/Launcher.qml` (the head, `pointHome`, `pointAt`), `shell/components/AppTile.qml`, `shell/components/LiveTile.qml`, `shell/services/MenuText.js` (`greeting` gone), `shell/services/Clock.qml` (`dayEn` gone), `tests/shell_menu_bare_test.sh` (new), `.github/workflows/ci.yml`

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
4. **One light, one cursor.** A tile or row the pointer comes onto after a
   real move (`Ui.keysShown` false, ADR 0346) becomes the chosen one
   (`pointHome`, `pointAt`): Enter opens what is lit and the arrows go on
   from it. While the keys have the light, the pointer moves nothing. A
   section header is never chosen. The light is `Ui.keysShown ? selected
   : hovered`, so the keys' cursor and the pointer's glass never show at
   once.

## Consequences

- The menu reads at a glance: the field, the apps, the system.
- Nothing per frame was added: two property writes on a hover change.
- `tests/shell_menu_bare_test.sh` holds the head, the bare icons, the one
  light and the pointer's cursor.
