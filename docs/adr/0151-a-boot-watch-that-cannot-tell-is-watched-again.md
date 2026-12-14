# 0151. A boot watch that cannot tell is watched again

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md)
  (how `tests/e2e/bootframes-x86_64.sh` turns a watch into a verdict).
  The conditions a boot must meet, and `MAX_GAP` (0.75 s), are unchanged.
- The ISO E2E flake "The boot from power-on to the installer, frame by
  frame" (about one main run in ten).

## Context

The step boots the unchanged ISO at three screen sizes and asks QEMU for
the screen every 0.1 s. `check_handoff.py --boot` fails a watch in which
two screens from first light to the installer are more than 0.75 s apart:
a black frame could have fallen between them unseen.

The two most recent failures on main were both that and nothing else:

- run 48989966954 (2026-12-12), 1024x768: "not watched closely enough to
  tell (a gap of 0.78 s, at most 0.75 s)";
- run 49123282666 (2026-12-13), 1920x1080: "a gap of 0.87 s".

No black frame, no early handover, the installer reached in time. The gap
is QEMU's screendump stalling on a shared runner's busy host, not the
boot. The verdict said so itself ("cannot tell") but was counted as a
failure, so a correct boot failed the job, and the whole ISO E2E was run
again by hand.

## Decision

1. `judge_boot` has three outcomes: pass, fail, and cannot tell (`None`):
   a gap wider than `MAX_GAP` when nothing seen failed. Everything seen
   that fails (no Simurgh, first light late, a black frame, the installer
   not reached) is checked first and fails at once, gap or no gap.
2. `check_handoff.py --boot` exits 3 for cannot tell (0 pass, 1 fail,
   2 unreadable, as before).
3. `bootframes-x86_64.sh` boots and watches a size again when its verdict
   is 3, at most `BOOTFRAMES_TRIES` watches (3). Each watch is kept for
   the artifact (`shots/SIZE`, `shots/SIZE-try2`, ...) and each verdict is
   printed. After the last watch a "cannot tell" is a failure, saying so.
4. `MAX_GAP` stays 0.75 s and the frame interval stays 0.1 s: the test
   does not become weaker, it only stops calling an inconclusive watch a
   failed boot.
5. The step's timeout goes from 14 to 22 minutes for the extra watches.

## Consequences

- A boot that really shows a black frame fails on its first watch.
- A boot watched badly three times in a row fails, naming all three: a
  runner that slow cannot pass this test, which is the honest answer.
- The job takes about 2 more minutes per watch repeated.

## Checked

- `tests/qmp_shots_test.sh`: a watch a second apart exits 3 (it exited
  1 before this change, so the check fails without it); a black frame in
  an equally sparse watch still exits 1.
- `shellcheck` on the script; the retry path runs in ISO E2E itself.
