# ADR 0363: the moving wallpaper costs what it shows

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0355 (moving backgrounds), ADR 0357 (themes finished: the still and the lock)
- Changes: `shell/services/MotionLogic.js` (`COVERED_AT`, `paceFps`, `useLayer`, `STILL_TRIES`), `shell/services/Motion.qml` (`slowed`), `shell/bar/MovingWallpaper.qml`, `shell/bar/Wallpaper.qml`, `themes/{porcelain,lapis}/theme.json` (`motion.fps`), `tools/motion-bench.sh` (new), `.github/workflows/ci.yml` (shellcheck of `tools/`), `tests/theme_motion_test.sh`, `crates/simurvan-theme/tests/{motion_background.rs,golden.tsv}`, `docs/THEMES.md`
- ADR 0361 is taken by an open pull request (#420) and 0362 may be in use by another branch, so this is 0363.

## Context

Saman measured Porcelain's moving wallpaper (Chini) on his laptop
(2026-12-28 21:27; i7-10750H, Intel UHD iGPU and a 4 GB NVIDIA card, on
mains, a foot/btop window over most of the screen): the iGPU 38 % busy at
2.96 W, the NVIDIA card 0 %, the CPU 2 %. The target is under 10 % on that
machine with no visible loss of beauty. Other programs were open (a
browser among them), so how much of the 38 % is the wallpaper's is not
known yet; `motion-bench` (below) measures exactly that.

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

1. **Each loop at the frames its art needs** (`theme.json`
   `motion.fps`): Chini **4** (its lines move 0.3 px a frame, under the
   eye's resolving step of about 1 arcminute ≈ 1 px on a 15.6" 1080p
   screen at 60 cm; the sheen steps 20 px of a 265 px glow, about 0.6/255
   of brightness a frame), Lajvard **10** (its dust drifts about 5 px a
   second, 0.5 px a frame; the nebula is soft), Abrisham stays **15** (a
   ribbon's bright edge, about 3 px wide, sways up to about 29 px a
   second). A theme of one's own still defaults to 15.
2. **The intro at 15 at least** (`MotionLogic.paceFps`): the intro moves
   fast (Chini's ink draws out at about 560 px a second), so for its
   2.4 s the Timer runs at the larger of the loop's fps and 15, then at
   the loop's. On battery (`Motion.slowed`) the battery fps holds in the
   intro too.
3. **Covered at 85 %** (`MotionLogic.COVERED_AT`): windows over 85 % of a
   screen freeze it, so a desktop in use (one or two tiled windows) does,
   as ADR 0355 meant ("tiled desktops usually do; only the gaps show").
   The windows are counted as their union, so grouped tabs on one
   rectangle count once (CodeRabbit on #421). The same decision table is
   unchanged: `covered` is still one fact.
4. **No picture under a covering layer**: once the moving wallpaper is
   drawn and faded in (`covering`), the picture under it is not drawn;
   it is back the moment the layer goes (a failure, a theme switch).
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
   someone changed during the run (CodeRabbit on #421). `--dry-run`
   says the plan and the sources found and changes nothing.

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

Per second (ms a frame × frames a second), the case Saman measured
(Porcelain has no picture of its own; partly covered): before 43.4 × 15 =
651 ms/s, after 43.4 × 4 = 174 ms/s, **3.75× less**; with a picture,
before 62.6 × 15 = 939 ms/s. Covered over 85 %: nothing is drawn.
Lapis 61.2 × 15 = 918 → × 10 = 612 ms/s; Night unchanged at 15 unless
covered or with a picture.

Pixels a second at 1920×1080 (shaded by the shader + written to the
screen by the shell), Porcelain: before 15 × (1.17 M + 2 × 2.07 M) =
17.5 M + 62.2 M; after 4 × the same = 4.7 M + 16.6 M; Hyprland's whole
screen 15 → 4 times a second. Lapis: 15 → 10 × (0.52 M + 4.15 M).

An estimate, not a measurement: if the iGPU's busy share follows the
frames, Porcelain's 38 % would be about 10 % (38 × 4 ⁄ 15) while the
wallpaper shows, and nothing over the still while a window covers 85 %.
`motion-bench` on the laptop decides it.

## Consequences

- Porcelain moves 4 times a second and Lapis 10 times; their intros at 15.
  Their shell theme files changed, so `golden.tsv` was made again: only
  `lapis.quickshell` and `porcelain.quickshell` changed.
- A desktop with one or two tiled windows shows the wallpaper's frozen
  frame in the bar's strip and the gaps; an empty or floating desktop
  moves as before.
- A cache that cannot be written gives no still for the lock after 5
  tries in one session (the lock falls back as ADR 0357 says).

## Not checked

- No GPU numbers: no GPU or Quickshell where this was built. The proxy
  above is a CPU rasteriser; the 38 % → about 10 % is arithmetic.
- The shell was not run: the QML was checked by tests that read it as
  text and by the logic under node, not on screen.
- Hyprland's own share of each frame (recompositing the screen) was not
  measured; it falls with the frames but is not split out by the proxy.
