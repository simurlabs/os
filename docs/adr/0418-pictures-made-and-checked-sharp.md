# 0418. A theme's pictures are made and checked sharp

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0027 decision 1 (no tracked file over 1 MiB) for a theme's
  wallpapers only; the picture rule in docs/THEMES.md, *Send one in* ("a
  3840x2160 landscape `.jpg` under 1 MiB")

## Context

Saman, 2027-01-01: every picture Simurvan ships should be clean, with no
soft edges, no blocks and no bands in a smooth sky.

A wallpaper goes wrong in four ways, and nothing in the repository held
any of them:

1. **Made larger by plain resizing.** A source smaller than the screen,
   stretched, is soft however it is saved afterwards.
2. **Saved too small.** The seven built-in wallpapers are JPEGs at
   quality 80 to 92 (read from their luminance tables: calm 92, dawn 88,
   soar 86, sunset 86, sunrise 82, lagoon 81, valley 80), every one with
   its colour at half resolution (4:2:0). Both were the price of the
   1 MiB rule (THEMES.md, and `tests/repo_hygiene_test.sh`, which fails
   any tracked file over 1 MiB): a 3840 x 2160 photograph does not fit
   in 1 MiB otherwise.
   Half-resolution colour fringes every saturated edge; low quality
   blocks the sky.
3. **Cut to 8 bits with nothing over the steps.** A dark, smooth
   gradient has fewer levels than it has pixels across; cut straight to
   8 bits it shows bands (measured on a night-sky gradient made with
   `make --grain 0`: runs of 57 to 60 identical rows between steps).
4. **Screenshots at a fractional scale.** At 1.25 or 1.5 every letter is
   resampled by the compositor before the shot is taken.

The careful practice for desktop backgrounds answers each of these:
downscale in linear light with Lanczos, a long edge of at most 6144,
colour kept sharp on saturated edges, an upscaler (not a resize) for a
small source, and a fine grain before the final cut to 8 bits.

## Decision

1. **`tools/pictures.py`**, standard library only for `check`:
   - `check` reads each JPEG's headers and holds **the rules every
     picture holds**: a JPEG of 8 bits in three YCbCr channels, 16:9,
     from 3840 x 2160 to 6144 wide, at most **4 MiB**, named
     `<n>-<name>.jpg`. All seven built-ins hold them today.
   - **The bar for a new or changed picture**: quality 92 or more (the
     libjpeg quality whose luminance table is nearest the file's, exact
     at every quality) and colour at full resolution (4:4:4). `check --new FILE` and `check --changed BASE` apply it.
   - `check` with no files holds every entry of every built-in
     `wallpapers/` folder to the rules (hidden files and folders too, so
     nothing there escapes the size rule), and every one to the bar
     except those in `BEFORE_BAR`: the seven from before this decision,
     each tied to the SHA-256 of the file it was. A file at one of those
     paths with other bytes is a new picture and is held to the bar. A
     picture leaves the list when it is made again from its source; none
     is ever added. A new or replaced built-in picture therefore fails CI
     unless it meets the bar.
   - A damaged header (a frame or quantization table cut short) is a
     fault of that file, reported, and the check goes on to the next.
2. **`make SOURCE OUT.jpg`** (ImageMagick 7):
   - measures the source as it will be drawn, after its EXIF
     orientation is applied (a portrait photo stored sideways is
     portrait), and never makes a picture larger by plain resizing: a source smaller
     than the target is enlarged only through an upscaler
     (`realesrgan-ncnn-vulkan`, `-s 4 -n realesrgan-x4plus` by default,
     `--model` for another), at most 4x, or refused; `--detail P` keeps
     P percent of the upscaler's own texture;
   - a source with a colour profile other than sRGB is refused rather
     than converted by guess;
   - works at 16 bits, scales in linear light with Lanczos to cover the
     target (`--gravity` chooses the crop), lays Gaussian grain of
     `--grain` levels (default 0.6 of 255, fixed seed, same at every
     brightness) before the cut to 8 bits, and saves at quality 94,
     4:4:4, progressive, with no metadata; then runs the bar on what it
     wrote.
3. **`shot OUT.png`** takes one screen with grim at its own pixels,
   without the pointer, and refuses a screen at a fractional scale.
4. The 1 MiB in *Send one in* becomes the bar above (at most 4 MiB), and
   `tests/repo_hygiene_test.sh` lets `themes/*/wallpapers/[0-9]*.jpg` (the
   names `check` reads as pictures) past its 1 MiB, because decision 1
   holds them to 4 MiB; a hidden or stray copy keeps the 1 MiB. Every other tracked
   file keeps ADR 0027's 1 MiB.

## Consequences

- A picture made by `make` from the same source at 4 MiB or less has
  no plain upscaling, no half-resolution colour and no bands. Re-made
  from the seven built-ins' decoded JPEGs (the originals are not in the
  repository), two of them came to about 2 MB each.
- The package, the ISO and the repository's history grow with each
  picture re-made at the bar: about 1 MB per picture today, up to 3 MB
  at most. Should that be too much, the one number to change is
  `MAX_BYTES` in `tools/pictures.py`. The seven built-ins
  are not re-encoded here: a JPEG saved again from a JPEG only loses
  more. Each is re-made when its source is at hand, and leaves
  `BEFORE_BAR`.
- `make` and `shot` are tools for the person making a theme; nothing
  they do runs on anyone's system, and nothing in a theme runs (ADR
  0252 holds).
- `tests/pictures_test.sh` (Arch lane, where ImageMagick is) holds every
  decision above with made-up and damaged headers, a photo stored
  sideways, a throwaway git repository (a replaced picture, a hidden
  file, a folder), fake `hyprctl`, `grim` and upscaler, and the built-in
  wallpapers themselves.
