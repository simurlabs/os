# 0400. The built-in themes are folders like one's own: one layout, one loader

- Status: proposed
- Date: 2026-12-31
- Builds on: ADR 0283 (a theme is a folder), ADR 0355 (moving backgrounds), ADR 0381 (theme.toml), ADR 0398 (a theme is just a folder)

## Context

Saman, 2026-12-31: themes are just folders, and the built-in ones should
be too: each in a self-contained folder with the same layout as one's
own, read by one loader.

What stood in the way:

- Each built-in theme was split in two files and three places: its
  colours in `themes/<name>/colors.toml`, the look of a moving one in
  `theme.json` beside it (embedded a second time as `BUILTIN_MANIFESTS`),
  and its pictures installed away from it, in
  `/usr/share/simurvan/wallpapers/<stem>.jpg`.
- So a built-in theme could not be copied into
  `~/.config/simurvan/themes/` as it is installed and worn as one's own,
  and the reader had a path for built-ins that one's own never took.

## Decision

1. **One file per theme.** Each built-in theme is
   `themes/<name>/theme.toml` (schema 1, ADR 0381), its `[background]`
   and `[motion]` in it; `colors.toml` and `theme.json` are gone from
   `themes/`. `theme migrate` proved every one byte for byte: the golden
   sums (`crates/simurvan-theme/tests/golden.tsv`) are unchanged, with the
   picture's path the one thing written back as it was before hashing.
2. **One reader.** `Theme::from_toml_str` reads a file that says its
   `schema` as a `theme.toml`, wherever it is (a built-in embedded in the
   program, a single file of one's own), and any other as a `colors.toml`
   from before. `BUILTIN_MANIFESTS` is gone: a built-in's background is
   its `theme.toml`'s, the installed folder's first (so the package's
   build reads its own staging copy), else the copy built in.
3. **Installed whole.** `packaging/stage.sh` installs each folder as it
   is in the repository, `/usr/share/simurvan/themes/<name>/` (its
   `theme.toml`, `wallpapers/`, films, `override/`, `preview.png`), every
   file 644: a theme is data and nothing in it runs.
4. **Pictures in their theme's folder.** A built-in theme's pictures are
   `/usr/share/simurvan/themes/<name>/wallpapers/<n>-<stem>.jpg`, the
   path the shell and the lock screen are given. A theme's
   `wallpaper = "valley.jpg"` finds the built-in picture of that stem in
   its theme's folder. `theme new --from <built-in>` writes `theme.toml`
   and names the picture by its stem.
5. **One release of the old paths.** The package keeps
   `/usr/share/simurvan/wallpapers/<stem>.jpg` as a link into each
   theme's folder, for a picture chosen on the Appearance page (or written
   in a theme) with its old path. The next release removes them.
6. **The Appearance page's pictures** are read from the folders: one's
   own themes' `wallpapers/`, then the built-in ones', after
   `~/Pictures/Wallpapers` and `~/Pictures`. Only names are listed; the
   page decodes the one it shows, at its size.

## Consequences

- A built-in theme and one's own are the same thing in the same layout;
  `cp -r /usr/share/simurvan/themes/sunset ~/.config/simurvan/themes/dusk`
  is a theme of one's own at once (ADR 0398).
- Adding a built-in theme is adding one folder and three list entries
  (`BUILTIN`, `BUILTIN_PICTURES`, `THEMES`); nothing is embedded twice.
- A choice saved with an old picture path keeps working for one release
  through the links; after it, `simurvan appearance` falls back to the
  theme's picture, as for any picture that is gone.
- Not tested here: the package built and installed (`tests/package_test.sh`
  needs an Arch build host; its new checks are written and shellchecked),
  and the shell drawing the new paths (no Quickshell here).
