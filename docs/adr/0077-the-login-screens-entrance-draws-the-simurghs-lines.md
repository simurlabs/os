# 0077. The login screen's entrance draws the Simurgh's lines in light, and costs the login nothing

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Builds on: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) (the Simurgh and one field; amended 2026-12-10: no lock, no eye), [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) (the login screen starts behind the boot screen's frame), [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (Return to the desktop as fast as greetd goes)

## Context

Saman, 2026-12-10 (delegated): a signature entrance of the Simurgh on the
login screen, continuing seamlessly from the boot screen's frame (same art,
same place), focused and precise; original art only (his Simurgh,
`docs/assets/simurgh/LICENSE`), nothing from the third-party distro; reduced motion means
static; smooth at 1920x1080 and 1024x768. Hard rule: zero cost to the
login's record. The field takes keys from the first frame and the
entrance gives way at once on Return.

## Decision

1. **Light along the bird's own lines.** The bird stays exactly as the boot
   screen left it. Over it, a front of light (gilt brought towards white)
   runs from the beak through the body to the tip of each wing and each
   plume of the tail, in the order a pen inside the bird would reach each
   point: each pixel's turn is its distance from the beak walked inside the
   bird, crossing the night between two strokes at four times the cost
   (`make-boot-art.py`, `trace_turns`). It takes 2.2 s.
2. **Images and opacity only.** The light is cut in 16 bands
   (`shell/greeter/art/trace-00..15.png`, half the bird's size, pinned by
   `boot-art.sha256`), each lit where the turn is near its own, so the
   bands sum to the whole bird; `Simurgh.qml` fades each in and out as the
   front passes. No shader: any GPU, and software rendering too. Only the
   two or three bands near the front are drawn in any frame.
3. **The wings settle.** As the front reaches the wings they open a
   breath's width (1.2 %) and settle back to rest; then the breath begins
   from rest. The first frame is the boot screen's picture, the last the
   resting bird: nothing jumps.
4. **Zero cost to the login.** The bands load off the first frame's way
   (asynchronous); the entrance starts once all are ready. Nothing that
   opens the field or gives it the keyboard refers to the entrance. Return
   (any phase but idle), a wrong password, or the good password's gilt end
   it in that frame: the light is gone and the wings are at rest.
5. **Reduced motion: static.** With motion reduced no band is made and the
   bird is the boot screen's, still.
6. The desktop's cover (`HandoffCover.qml`) never enters: it is the held,
   gilt bird of 0074 from its first frame.

## Consequences

- 16 small images (70 KB) in the greeter's art; about 8 MB of textures
  while they are loaded.
- The bench (`tests/e2e/bench-x86_64.sh`) is the proof that the record
  does not move: Return to the desktop with the entrance against without.

## Test

- `tests/greeter_test.sh`: the login screen's bird enters, the cover's
  does not; the bands exist and are pinned; drawn from the bird's shape;
  input accepted during the entrance (nothing opening the field waits for
  it); Return ends it at once; loaded asynchronously, started when ready;
  reduced motion static; no breath while it enters.
- Renders (headless sway, software rendering) at 1920x1080 and 1024x768:
  frame strips and a short video.
