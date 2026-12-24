# ADR 0301: A page arrives in layers

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0246 (the panel's reveal), ADR 0245 (motion on the render thread), ADR 0299, ADR 0300
- Changes files: `shell/components/Arrival.qml` (new), `shell/panels/Panel.qml`; test `tests/shell_arrival_test.sh` (in CI)

## Context

A panel's card grows and fades in (ADR 0246), but its whole page appeared
at once. Saman (2026-12-24, 03:15) asked for a layered arrival, built
"clean and principled".

## Decision

- One component, `Arrival`, in the panel. Every page gets it with no work
  of its own: the page's column's visible sections (the summary, the
  readings, the tools, the list) arrive one after another.
- Each section rises 8 px and fades in over 96 ms, 18 ms after the one
  before; the fourth section and the ones after it start together, so the
  whole arrival ends within 150 ms.
- Render-thread animators only (`OpacityAnimator`, `YAnimator`), a fixed
  set of eight steps (no objects made per open), nothing with reduced
  motion. A section with an opacity of its own is left alone.
- The page waits one frame unseen, so every section starts where the
  layout put it; the card's own reveal covers that frame.
- Opening again finishes any arrival still running. Leaving stays the
  panel's one fade.

## Consequences

- The eye reads a panel in order: the answer, then the readings, then the
  tools, then the list.
- The page's content shows one frame after the card's first frame; the
  open-to-first-frame budget (ADR 0266) still measures the card.
- `tests/shell_arrival_test.sh` holds the timings and the rules.

## Review follow-up (2026-12-24)

A section's own opacity and position are never written. A `Binding` holds the
opacity at 0 for the turn and gives the section's own binding (a muted Sound
row's 0.55) back afterwards; the rise is a `Translate`, so a layout that moves
the section meanwhile (Battery history arriving above the controls) is not
undone by the end of the animation. The column is looked for inside a scroll
container too (Display's `Flickable`). The rise is a GUI-thread
`NumberAnimation` on the Translate for 96 ms; the fade stays a render-thread
animator.
