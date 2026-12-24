# ADR 0298: The shell answers in glass

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0200 (how panels answer a person), ADR 0245 (one set of durations), ADR 0246 (soft corners), ADR 0297 (the Wi-Fi row's soft hover)
- Changes files: `shell/services/Theme.qml`, `shell/components/Feel.qml`, `ToolTile.qml`, `Button.qml`, `IconButton.qml`, `ListRow.qml`, `LiveTile.qml`, `AppTile.qml`, `MenuTab.qml`, `PageHeader.qml`, `Segmented.qml`; test `tests/shell_glass_test.sh` (in CI)

## Context

Saman (2026-12-24, 02:35 to 02:44) liked a very soft hover (a faint fill
with a faint edge) and asked for the whole shell to answer that way, but
ours: more modern and cleaner than what it was learned from, never a copy,
principled and light. Until now each component had its own hover: a tone
lighter (`Qt.lighter(Theme.raised, …)`), plain `raised`, or half of it,
so tiles, rows, tabs and buttons each answered a little differently.

## Decision

One language, in `Theme` tokens, spoken by every component:

1. **Glass under the pointer**: the text's own colour at 7 % with a 1 px
   edge of it at 20 %, on the component's own radius. It is tinted by the
   theme's text, so it reads right in every theme, light or dark, with no
   per-theme value.
2. **Lit from above** (rows): a finer line just inside the top edge, the
   text's colour at 12 % fading to nothing at both ends.
3. **A light under the pointer** (rows): the shell's own still radial
   light (`Light.qml`, 180 px, 10 %), centred on the pointer and clipped
   to the row, so the glass is brightest where the person points. None
   with reduced motion.
4. **Pressed**: the glass deepens to 13 %.
5. **The keys' cursor is the accent's glass** (12 % fill, 55 % edge),
   never the pointer's grey, so a keyboard user and a mouse user never
   confuse where they are; armed (red) and busy (the running line) stay.
6. **Motion**: the glass arrives in 90 ms and leaves in 240 ms (quick
   in, soft out); none with reduced motion.
7. **No relayout**: the edge is always 1 px and only its colour changes.

## Consequences

- One place (`Theme`) sets how the whole shell answers; a component asks
  for `glassHover`, `glassEdge`, `glassPressed`, `cursorFill`, `cursorEdge`.
- The light is built only for the row under the pointer (a `Loader`), and
  every fade in `Feel`, the busy line included, is a render-thread animator,
  never script per frame: a list of rows costs nothing at rest.
- `tests/shell_glass_test.sh` fails if a component brings back a hover of
  its own.
