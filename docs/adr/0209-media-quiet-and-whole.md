# ADR 0209: Media, quiet and whole

- Status: proposed (2026-12-16)
- Builds on: ADR 0190 (the Media panel), ADR 0200 (how panels answer a person), ADR 0208 (quieter panels)

## Context

Saman (2026-12-16): panels should be simple and clean; Media was next.
The Media panel (ADR 0190) opened on the cover with four lines beside it
(title, artist, album, player), a boxed accent play button with a ring,
a fixed list of keys, and no way to move through a track from the
keyboard. It said nothing when a key was pressed and could drop the
keyboard when a player went away.

## Decision

1. The panel opens with its answer, as every panel does: "Playing",
   "Paused" or "Nothing playing" large, and under it the app playing
   (`Media.appName`). With nothing playing, that line says what to do.
2. A large square cover (120 px) with only the title (up to two lines)
   and the artist beside it. The album and the player line go.
3. Where it is: a 2 px line that eases to each new position; a click
   seeks where the player can.
4. Shift+← and Shift+→ move ten seconds (`Media.seek`), where the player
   can seek. Each key is answered on the summary for 1.8 s ("✓ 10 s on",
   "✓ Paused", "✓ Next").
5. The play button is a quiet square with the accent icon and the Feel
   fill when chosen; no box of accent colour, no ring.
6. The keys at the foot follow what the player can do now, and show only
   once the keyboard is in use (ADR 0208).
7. When a player goes or a new one comes, the keyboard stays on the panel.

## Consequences

- Keyboard reach grows (seeking); nothing is taken from the mouse.
- Previewed with a stand-in MPRIS player on a private session bus
  (`preview/bin/fakempris.py`), not a real app; a real browser tab or
  music app is not verified.

## Tests

`tests/shell_media_test.sh` (14 checks; 2 pass before) runs in CI.
`tests/shell_hci_test.sh` gains 4 ADR 0209 checks (52 in all).
