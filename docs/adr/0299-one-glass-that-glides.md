# ADR 0299: One glass that glides

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0298 (the shell answers in glass), ADR 0297 (the Wi-Fi row's soft hover), ADR 0200 (how panels answer a person)
- Changes files: `shell/components/GlideGlass.qml` (new), `ScrollList.qml`, `Feel.qml`, `shell/services/Theme.qml`; test `tests/shell_glide_test.sh` (in CI)

## Context

With ADR 0298 every row wore its own glass: moving down a list, one row's
glass faded out while the next one's faded in. Saman (2026-12-24, 03:04)
agreed to go further than what the shell was compared with, which paints
a highlight per item: one glass per list that travels with the pointer.

## Decision

- A `ScrollList` holds one `GlideGlass`. The rows in it (`Feel`) hand it
  their hover and where the pointer is on them; they wear no glass of
  their own while it does.
- The glass glides to the next row in `Theme.glide` (180 ms, eased out) by
  a `YAnimator`, on the render thread. It arrives in place the first time
  rather than sliding in from wherever it last was, and with reduced
  motion it simply stands on the row.
- Crossing the gap between two rows, it waits 70 ms for the next row
  before letting go, so it glides instead of blinking.
- It is lit as a row's glass is (ADR 0298): a fine line along its top and
  the shell's still light under the pointer, built only while it is shown.
- When rows come or go under it, it follows its row.
- Unchanged: the keys' cursor is still the row's own accent glass, armed
  rows still turn red, and a pressed row still deepens. A row outside a
  list (a page's single row) keeps its own glass.

## Consequences

- One glass per list instead of one per row: fewer items answer the
  pointer, and the motion says where the pointer is going.
- `tests/shell_glide_test.sh` holds the rules: one glass, render-thread
  motion, arrival in place, the gap, the light only while shown.
