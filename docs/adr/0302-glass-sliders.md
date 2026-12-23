# ADR 0302: Glass sliders

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0298 (the shell answers in glass), ADR 0287 and 0293 (the sound rows), ADR 0246
- Changes files: `shell/components/SliderBubble.qml` (new), `VolumeRow.qml`, `LineSlider.qml`; test `tests/shell_sliders_test.sh` (in CI)

## Context

The sliders' grooves were a flat tint of their own, outside the glass the
rest of the shell now speaks (ADR 0298), and a level being dragged was
read only at the row's far end. Saman (2026-12-24, 03:21) asked for glass
sliders.

## Decision

- The groove of the sound rows and the menu's slider is the shell's glass:
  `Theme.glassHover` with its 1 px `Theme.glassEdge`.
- While the hand holds a sound slider, its value shows in a small glass
  pane just above the knob. It follows the knob in the same frame, stays
  inside the track, comes in quickly and leaves softly on the render
  thread, and is never there at rest or while muted.
- On a line that goes past 100 (a boosted output), the hand is held at 100
  within 3 points either side, so full is easy to find and going past it
  is a choice. The keys step as they did.

## Consequences

- Sliders belong to the same glass as rows, tiles and buttons.
- The value is read where the eye already is, the knob.
- `tests/shell_sliders_test.sh` holds the rules.
