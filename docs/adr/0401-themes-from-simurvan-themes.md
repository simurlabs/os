# ADR 0401: The themes come from simurvan-themes, pinned like the recipes; Edge gets green themes commits, Release candidate only tagged themes

- Status: proposed
- Date: 2026-12-31
- Builds on: ADR 0236 (an own package from a pinned upstream), ADR 0374 (the channels), ADR 0383 (release branches feed rc), ADR 0387 and 0388 (another repository builds and tests, this one publishes), ADR 0398 (themes are just folders), ADR 0399 (theme check notices), ADR 0400 (the built-in themes as folders)
- Changes: `packaging/simurvan-themes/PKGBUILD` (new), `packaging/themes-pin.sh` (new), `packaging/build-packages.sh` (`--simurvan-themes`), `.github/workflows/packages.yml`, `packaging/publish-github.sh` (`NEVER_SAME_BYTES`), `packaging/simurvan/PKGBUILD` (depends), `iso/build.sh`, `iso/make-image.sh`, `crates/simurvan-install-core/src/steps.rs` (step 9), `docs/CHANNELS.md`, `tests/themes_pin_test.sh` (new); in simurlabs/simurvan-themes, `.github/workflows/bump-os.yml` and `tools/bump-os.sh`

## Context

New themes (seven to start: catppuccin, catppuccin-latte, everforest,
gruvbox, nord, rose-pine, tokyo-night) are pictures and films, hundreds of
megabytes, made and reviewed apart from the code. Saman wants one
repository for them, `simurlabs/simurvan-themes`, where adding a theme is
adding a folder, and a release rule: when he announces a release
candidate with new themes, only machines that chose Release candidate and
update get them; everyone gets them when he releases.

This repository already has that rule for everything it ships (ADR 0383):
Edge is main, Release candidate the newest `release/X.Y`, Stable exactly
Release candidate's files. And it already takes packages from another
repository without a second publisher (ADR 0387, 0388: the recipes at a
pinned commit, signed into `[simurvan]`). A second channel model in the
themes repository, a second key, or a second pacman section would be
more moving parts for the same result.

## Decision

1. **One package, `simurvan-themes`, built here from a pinned commit.**
   `packaging/simurvan-themes/PKGBUILD` names `_commit`, a full commit of
   simurvan-themes, and `pkgver`, that commit's version there: `X.Y.Z` or
   `X.Y.ZrcN` at its tags `vX.Y.Z` and `vX.Y.Z-rc.N`, else
   `<tag>.rN.g<commit>` (or `0.0.0.rN.g<commit>` before the first tag).
   Both move together in one pull request; `prepare()` refuses a pkgver
   that is not the commit's own, and `check()` runs the repository's own
   layout check. It installs every theme folder as it is to
   `/usr/share/simurvan/themes/<name>/`, every file 0644. `simurvan`
   depends on it; the ISO and the installer carry it like the other own
   packages. A rebuild carries makepkg's build time, so it is built only
   when its version is not published (`NEVER_SAME_BYTES`), and a release
   branch reuses testing's file (ADR 0383 decision 7).
2. **Which pin a branch may serve: `packaging/themes-pin.sh`.** The
   Packages build asks it before building, beside `channel-lock.sh feed`:
   - `main`: only a commit of simurvan-themes' `main` whose latest
     Check run and latest Package run for its push both concluded
     success, asked of GitHub's API with the job's token (the runs are
     public; the token only lifts the rate limit). An answer that cannot
     be read refuses, as an unchecked pin. Edge has every green theme.
   - `release/X.Y`: only a release tag of the line X.Y (`X.Y.ZrcN` or
     `X.Y.Z`), never a commit between tags. A theme reaches Release
     candidate only when it was tagged for it.
   - `release/X.Y` whose Cargo version is final (`X.Y.Z`): only the
     themes' release `X.Y.Z`. So the last candidate serves the themes'
     release, and Stable, as Release candidate's bytes, can only ever get
     a released set of themes.
   A refused pin stops the build with the reason, like a wrong version.
   The check is a step of its own before the build, so the token never
   reaches makepkg or what it downloads (audit SH-7).
3. **The themes repository builds and tests; it does not publish to
   machines.** Its own CI checks every changed theme (layout, films,
   `simurvan theme check` from this repository at a pinned commit), and a
   tag makes a GitHub release (pre-release for `-rc.N`, latest for a
   release) to read and try. Every file a machine installs is signed here,
   by the repository key, as before.
4. **Edge moves by one pull request from the themes repository.** Its
   Bump OS workflow, once Check and Package both passed on a push to its
   `main`, resets the branch `bot/themes-bump` here onto `main` with one
   commit moving `_commit` and `pkgver` (pkgrel back to 1) to the newest
   green commit, and opens or updates the one pull request "chore(themes):
   Edge takes simurvan-themes <commit>", listing the commits since the
   current pin and linking both runs. It uses that repository's
   `OS_BUMP_TOKEN` (a fine-grained token for this repository only,
   contents and pull requests), and proposes nothing until this recipe is
   on `main`. Rolling Edge back is reverting the bad change in
   simurvan-themes, whose next bump brings the old themes under a newer
   version; reverting the bump here would pin an older version, which
   publishing refuses.
5. **The themes' version follows the OS release it is for**: themes
   `v0.2.0-rc.1` with OS `0.2.0-rc.1`, `v0.2.0` with `0.2.0`.

## How a release with new themes goes

1. Themes are merged in simurvan-themes; once their Check and Package
   pass, the bump pull request here moves `main`'s pin. Merged, Edge gets
   them.
2. Saman tags simurvan-themes `vX.Y.Z-rc.N`; a pull request into
   `release/X.Y` pins that tag. Release candidate gets them, and only it.
3. Saman tags `vX.Y.Z` (on the last candidate's commit when nothing
   changed); `release/X.Y` pins it with its final version; Promote's
   release puts those files on Stable.

## Consequences

- One repository, one key, one channel model: the themes follow
  `simurvan` through Edge, Release candidate and Stable with one extra
  rule, written in one script.
- A theme that is not tagged cannot reach Release candidate or Stable,
  and one whose checks did not pass cannot reach Edge.
- Building `main` asks GitHub's API about the pin; when it cannot be read,
  the build stops rather than serving an unchecked pin, and a re-run
  heals it.
- The themes are read from `/usr/share/simurvan/themes/<name>/` as
  folders, which needs ADRs 0398 to 0400 (pull requests #484 and #485) merged
  first; until then the package installs files nothing lists. This change
  is to be merged after them.
- The ten built-in themes in `themes/` stay where they are for now.
  Moving them to simurvan-themes is a later change, one folder each.
- The ISO grows by the package (about 360 MB of pictures and films).

## Not decided here

- Whether the built-in themes move to simurvan-themes, and when.
- Git LFS for the pictures and films there (the package does not change).
- aarch64: the recipe is x86_64 like yaru-icon-theme (ADR 0236); `any` is
  one line once the aarch64 copy carries the desktop. Until then simurvan
  asks for it in `depends_x86_64`, so the aarch64 copy, which has none,
  installs simurvan without it.
