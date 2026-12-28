# ADR 0363: the moving wallpaper costs what it shows

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0355 (moving backgrounds), ADR 0357 (themes finished: the still and the lock)
- Changes: `shell/services/MotionLogic.js` (`coverage` as a union, `paceFps`, `useLayer`, `STILL_TRIES`), `shell/services/Motion.qml` (`slowed`), `shell/bar/MovingWallpaper.qml` (and its state report), `shell/bar/Wallpaper.qml`, `tools/motion-bench.sh` (new), `.github/workflows/ci.yml` (shellcheck of `tools/`), `tests/theme_motion_test.sh`, `crates/simurvan-theme/tests/motion_background.rs`, `docs/THEMES.md`
- ADR 0361 is taken by an open pull request (#420) and 0362 may be in use by another branch, so this is 0363.

## Context

Saman measured Porcelain's moving wallpaper (Chini) on his laptop
(2026-12-28 21:27; i7-10750H, Intel UHD iGPU and a 4 GB NVIDIA card, on
mains, a foot/btop window over most of the screen): the iGPU 38 % busy at
2.96 W, the NVIDIA card 0 %, the CPU 2 %. The target is under 10 % on that
machine with no visible loss of beauty. Other programs were open (a
browser among them), so how much of the 38 % is the wallpaper's is not
known yet; `motion-bench` (below) measures exactly that.

### The first real numbers (2026-12-28 22:5x)

Saman ran `motion-bench` on the same laptop against **main** (before this
change), without intel-gpu-tools, so the iGPU figure is rc6 busy:

| half | igpu_busy (rc6) | iGPU clock | package | uncore | qs CPU |
|---|---|---|---|---|---|
| moving | 29.0 % | 417 MHz | 16.58 W | 1.00 W | 0.2 % |
| still | 33.9 % | 453 MHz | 19.07 W | 1.67 W | 0.2 % |

The still half read *higher* than the moving one: on main the moving
wallpaper's cost is within the noise of the still, and the 30–38 % iGPU
busy is the baseline of the other programs on the screen, not the
wallpaper. Two limits on reading it: rc6 busy is the time any part of the
GPU was awake (the display, video, every program's drawing), not render
load; and main's shell does not say what the wallpaper did, so this run
cannot prove its moving half moved (the shell's CPU was the same 0.2 % in
both halves). Hence point 8 below. The "38 % → about 10 %" in an earlier
draft of this record was arithmetic on frames, not a measurement, and is
withdrawn.

### Where the cost comes from (read from the code)

Every tick of the Timer costs one whole chain: the shader drawn into its
layer, the shell's window drawing the layer to the screen (its clear and
the layer's pass, plus the picture's when there is one), then Hyprland
drawing the whole screen again, every window and bar over the wallpaper
included, since the wallpaper's surface changed everywhere. So the cost
is about frames a second times a mostly fixed chain. What drove it:

1. **More frames than the art moves.** Chini moved at 15 fps although its
   lines turn about 1.2 px a second at 1080p (a star turns 45° in 60 s,
   its ink at most 0.086 of the screen's height from its centre), so most
   frames moved its lines less than a tenth of a pixel. Its one faster
   thing, the glaze sheen, is a glow about 265 px wide (σ) crossing at
   about 79 px a second at 10 % strength.
2. **The 97 % cover never came.** "Covered" (frozen) needed windows over
   97 % of the screen. One tiled window under the 40 px bar with 14 px
   gaps covers about 92 % of a 1920×1080 screen, two side by side the
   same, so a desktop in use (Saman's btop) kept the wallpaper moving at
   full rate behind it, for the bar's strip and the gaps.
3. **The picture under an opaque layer.** A theme with a picture (or one
   chosen in Appearance) kept drawing it, a whole screen of texture,
   under the opaque moving layer on every frame.
4. **The still's shot could stay forever.** The still for the lock (ADR
   0357) is grabbed from a second, full-size shader under the live layer,
   drawn again with every frame until the grab is saved, and grabbed
   again every 700 ms. A cache that could not be written kept both
   forever.

Points 1 and 2 were read from the code before any real number; the
measurement above did not bear them out, so they are not acted on
(Decision 1 and 3). Points 3 and 4 are waste whatever they cost.

Checked and found not to be a driver:

- `layer.textureSize` does cut the shader's work: Qt draws the layer's
  subtree into a texture of that size, so the ShaderEffect is shaded at
  the layer's pixels, not the screen's (the proxy below agrees: Chini at
  full size 41.4 ms a frame, into its ¾ layer 22.9 ms; Lajvard 161 ms and
  40 ms at ½).
- The Timer runs only while moving and seen; frozen, still, stopped and
  hidden draw nothing new. Time is written by the Timer, never a
  `NumberAnimation`. The intro ends after its seconds.
- The wallpaper is its own layer-shell surface (`simurvan-wallpaper`, at
  the background), apart from the bar and the panels, so the shell redraws
  only that window. Blur is off in Hyprland (`look.lua`), so no blur is
  recomputed over a changing wallpaper.

Considered and not done:

- **Baking the static part.** Chini's still part (the glaze, the rim's
  pool, the vignette) is a few operations a pixel; every ink pixel moves
  (the stars turn), so a baked texture would add a read and remove
  nothing that costs.
- **A noise texture for Lajvard.** It would change the look (another
  noise), and Lapis is not what was measured; for a measured follow-up.

## Decision

1. **Built-in loops stay at 15 frames a second.** An earlier draft cut
   Chini to 4 and Lajvard to 10 (their art moves under a pixel a frame
   there). Fewer frames change how a loop looks, if only slightly, and
   the measurement above found nothing to win, so it is not done; a
   theme can still set its own `motion.fps`.
2. **The intro at 15 at least** (`MotionLogic.paceFps`): for a theme of
   one's own with a slow loop, the intro (fast: Chini's ink draws out at
   about 560 px a second) runs at the larger of the loop's fps and 15 for
   its seconds, then at the loop's. On battery (`Motion.slowed`) the
   battery fps holds in the intro too. At 15 (every built-in) nothing
   changes.
3. **Covered stays at 97 %** (`MotionLogic.COVERED_AT`), as ADR 0355 had
   it. 85 % was tried (one tiled window under the bar covers about 92 %),
   but it freezes the wallpaper in the bar's strip and the gaps, a change
   you can see, for no measured gain. The windows are now counted as
   their union, so grouped tabs on one rectangle count once (CodeRabbit
   on #421): that is a fix whatever the threshold.
4. **No picture under a covering layer**: once the moving wallpaper is
   drawn and faded in (`covering`), the picture under it is not drawn;
   it is back the moment the layer goes (a failure, a theme switch, an
   intro with no loop that has played to its end: Qt clears the video
   then, so the film is no longer playing and stops covering,
   `MotionLogic.filmEnd`; CodeRabbit on #421).
5. **No layer at full size** (`MotionLogic.useLayer`): at a share of 1
   the shader draws straight into the window; a layer there only adds a
   pass.
6. **The still's grab is tried 5 times** (`MotionLogic.STILL_TRIES`),
   counted again for a new file (a new theme or size), then given up: the
   full-size shot never stays under the live layer.
7. **`tools/motion-bench.sh`**, a tool for measuring in the source tree,
   not installed (ADR 0324 holds the installed system to what it runs,
   and this reads intel_gpu_top and nvidia-smi when they are there): run
   from a checkout or its raw URL. Motion set
   to Moving for 30 s, then Still for 30 s, the person's settings file put
   back after (also on Ctrl+C), and the two printed side by side: Intel
   GPU busy from its idle counter (i915 `rc6_residency_ms`, xe
   `idle_residency_ms`) and its clock, intel_gpu_top's Render/3D and GPU
   watts when it runs as the user, AMD `gpu_busy_percent`, NVIDIA's
   utilisation and watts only when the card is awake already, the shell's
   own CPU, and RAPL package and uncore watts (root only on most kernels:
   with `--watts`, sudo asks once and reads only those counters). It
   refuses to run as root, writes the settings file only after a backup is
   made, refuses one that is a link (Greptile on #421), stops when it
   cannot write it, and leaves alone (backup kept, path said) a file
   someone changed during the run (CodeRabbit on #421), and puts the file
   back after a write of its own that failed half way (Greptile on #421).
   `--dry-run` says the plan and the sources found and changes nothing.
8. **The bench knows what it measured.** Each screen's wallpaper writes
   `$XDG_RUNTIME_DIR/simurvan/motion/<screen>.json` whenever what it does
   changes (an event, never a clock): its kind, its mode, its fps, whether
   its Timer ticks (`pacing.running`; a film: playing), its layer, and
   every fact that decides it (Motion set to Still, covered, on battery,
   power saver, reduced motion, idle or locked). After each switch the
   bench waits up to 5 s for the report to agree, and reads it again at
   the half's end. A moving half where nothing ticks, or a still half
   where a Timer still ticks, stops the run with the reason and no rows;
   one that changed during the half prints its rows marked INVALID and
   exits 3, and so does one whose report was rewritten during the half
   (a pause and a restart, such as a fullscreen window opened and closed,
   which the end check alone would miss; Greptile on #421). Reports older
   than the running shell are not read, nor one marked gone (a screen's
   wallpaper writes "gone" as it goes, synchronously) or of a screen
   `hyprctl monitors` no longer shows (Greptile on #421); those still
   count as a change during a half, so a screen unplugged mid-half marks
   its row INVALID, and so does a half whose list of screens from
   `hyprctl monitors` differs at its end from its start, whatever the
   reports say (Greptile on #421). A screen is a monitor's own `name`
   in `hyprctl monitors -j`, not the nested workspaces' names, so a
   workspace switch is no change (Graphite on #421). Still is verified
   only when every screen Hyprland shows sent a usable report (one with
   none, or marked gone, may still move), else UNVERIFIED; and a half
   verified at its switch that ends without a verified report (one gone
   while it settles, or removed while it measures) prints its rows
   marked INVALID and exits 3; the bench reads the reports again once
   settled and at the end (CodeRabbit on #421). A shell
   that reports nothing (main, before this) gives rows marked UNVERIFIED.
   Under the rows it says that igpu_busy is rc6, not render load, and
   asks for intel-gpu-tools (`intel_gpu_top`, with
   `kernel.perf_event_paranoid=0` for the run) for Render/3D busy and GPU
   watts.

## Proxy numbers (no GPU here)

Measured in headless Chromium on SwiftShader (a CPU rasteriser, 2 ARM
cores), running the repository's own `shell/shaders/*.frag` (GLSL 440 to
GLSL ES 3.00 by text) at 1920×1080, ms a frame, 3 frames after a warm-up.
These show relative fragment work only; **they are not GPU numbers**.

| Theme (shader, share) | shader at full size | into its layer | layer + clear + layer to screen | + picture under it | + the still's shot under it |
|---|---|---|---|---|---|
| Porcelain (Chini, ¾) | 41.4 | 22.9 | 43.4 | 62.6 | 103.3 |
| Lapis (Lajvard, ½) | 161.1 | 40.3 | 61.2 | 79.1 | 238.6 |
| Night (Abrisham, ½) | 159.5 | 39.8 | 60.4 | 79.2 | 235.3 |

These say which parts of a frame cost the most fragment work (the
picture under the layer, the still's shot), which is what points 4–6
remove. They say nothing about watts or the share of a real GPU, and no
estimate of either is made from them.

### Zero-risk, kept

What stays changes no pixel on screen while moving: the picture is not
drawn only where an opaque layer covers it (4), a layer at full size
drew the same pixels with one more pass (5), the still's grab is
bounded (6, the lock falls back as ADR 0357 says if all 5 fail), the
union is a counting fix (3), and the intro pacing changes nothing for a
loop at 15 (2). The report (8) is a small file in the runtime folder
written on change.

## Consequences

- Every built-in theme moves as before, at 15 frames a second, and
  freezes as before (fullscreen, or windows over 97 %).
- A cache that cannot be written gives no still for the lock after 5
  tries in one session (the lock falls back as ADR 0357 says).
- `$XDG_RUNTIME_DIR/simurvan/motion/` holds one small file per screen
  (an unplugged screen's says "gone"; the bench reads only files newer
  than the running shell, of screens Hyprland shows).

## Not checked

- No GPU numbers here: no GPU or Quickshell where this was built. The
  only real numbers are Saman's run on main above (rc6, no Render/3D).
- Whether the moving half of that run moved: not shown (main has no
  report). A run of this branch's bench with intel-gpu-tools settles it.
- The shell was not run: the QML was checked by tests that read it as
  text and by the logic under node, not on screen.
- Hyprland's own share of each frame (recompositing the screen) was not
  measured; it falls with the frames but is not split out by the proxy.
