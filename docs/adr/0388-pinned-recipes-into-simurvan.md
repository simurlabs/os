# ADR 0388: The pinned recipes repository's packages, built and signed into [simurvan]

- Status: proposed
- Date: 2026-12-31
- Step 1 of ADR 0387
- Changes: `packaging/repo.conf` (`PKGS_COMMIT`), `packaging/channel-lock.sh` (`lacks`, `reuse` on the recipes), `packaging/check-packages.sh` (`PKGS_RECIPES`), `.github/workflows/packages.yml` (build, new job `pkgs-build`, publish), tests

## Context

ADR 0387 decided that `[simurvan]`'s one publisher serves the recipes of a
pinned commit of the recipes repository, in its own channels. It said the
publish would take that commit's build artifacts. The recipes repository's
CI builds only the recipes a push changed and keeps artifacts 14 days, so
no single run holds a pinned commit's whole set, and an artifact read from
another repository needs a token the publish does not otherwise use.

## Decision

1. **The pin.** `PKGS_COMMIT` in `packaging/repo.conf`, a full commit of
   the recipes repository (REPO_GITHUB, whose releases already serve
   `[simurvan]`). Moved by a pull request.
2. **Built here, from the pinned recipes, only what a channel lacks.**
   The Packages build clones the recipes repository at the pin (its whole
   history without file contents, so a recipe's build time is the one its
   own CI uses) and asks `channel-lock.sh lacks` which recipe folders have
   a package the channel does not serve at the recipe's version. Each is
   built by the new `pkgs-build` job, one job per recipe, in the
   container and with the tool the recipes CI uses (`bin/build`), no key,
   no secret, read-only permissions; its packages are a 3-day artifact.
   An unchanged recipe is never rebuilt, so one name and version stays one
   file. For rc, the recipes testing serves at the pinned versions are
   taken from testing (`reuse`, ADR 0383), and only what testing lacks is
   built.
3. **One owner per name.** A recipe naming a package that `packaging/`
   builds (`yay` and `heroic-games-launcher` today) is left to
   `packaging/`; which side keeps it is settled in the recipes repository
   with step 2 of ADR 0387.
4. **Checked before the key.** `check-packages.sh` allows the names the
   pinned recipes build (`PKGS_RECIPES`, the publish job's own clone at the
   pin, not the build's) beside this checkout's, on testing and rc, never
   on a -nonfree channel. The keyring check and every other check are
   unchanged.
5. **A recipe never holds the OS back.** The publish runs when a recipe's
   job failed: the channel still lacks it, so the next run builds it
   again, and the failed job says which.

## Consequences

- The recipes reach testing with the next green push to main; nothing on
  machines changes (same section, key and channels).
- The first run after this builds every pinned recipe (32 jobs, side by
  side); later runs build only recipes whose version moved.
- aarch64 is not built from the recipes yet (ADR 0387: after x86_64 is
  stable).
- Not yet in the menu: `apps.json` entries are step 3 of ADR 0387.
