# ADR 0388: The pinned recipes repository's packages, built and signed into [simurvan]

- Status: proposed
- Date: 2026-12-31
- Step 1 of ADR 0387
- Changes: `packaging/repo.conf` (`PKGS_COMMIT`), `packaging/pkgs-recipes.sh` (new), `packaging/channel-lock.sh` (`lacks`, `keep`; absolute folders), `packaging/check-packages.sh` (`PKGS_RECIPES`), `.github/workflows/packages.yml` (build; new jobs `pkgs-build`, `pkgs-publish`), `.github/workflows/promote.yml`, tests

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
   `[simurvan]`). Moved by a pull request. Every job that reads the
   recipes checks them out at the pin itself with
   `packaging/pkgs-recipes.sh` (one place instead of a clone in five jobs;
   its whole history without file contents, so a recipe's build time is
   the one its own CI uses), never from another job's copy.
2. **Built here, only what a channel lacks.** The Packages build asks
   `channel-lock.sh lacks` which recipe folders have a package the
   channel does not serve, or serves older than the recipe's version
   (never newer: a channel a later pin already moved on is not stepped
   back). It asks before the commit's own "already published" check, so a
   run for a commit already in the channel still builds a recipe an
   earlier run failed. Each lacking recipe is built by `pkgs-build`, one
   job per recipe, in the container and with the tool the recipes CI uses
   (`bin/build`), with read-only permissions and no secret; its packages
   are a 3-day artifact. An unchanged recipe is never rebuilt, so one name
   and version stays one file. For rc, what testing serves at the pinned
   versions is taken from testing (`reuse`, ADR 0383), and only what
   testing lacks is built.
3. **Their own publish.** `pkgs-publish` signs them into the channel,
   apart from the OS's own `publish`: a slow or failed recipe never holds
   `simurvan` back, and never reorders its commits (an earlier commit's
   recipes finishing late cannot make its older `simurvan` reach the
   publish after a later one's). It waits in the same publish lock; once
   it holds it, it reads the channel again and leaves out what the
   channel no longer lacks (`channel-lock.sh keep`), so a later run that
   went first is never stepped back. It runs when some recipes failed,
   with what built; the channel still lacks the rest, so the next run (or
   a re-run of this one) builds them again.
4. **One owner per name.** A recipe naming a package that `packaging/`
   builds (`yay` and `heroic-games-launcher` today) is left to
   `packaging/`; which side keeps it is settled in the recipes repository
   with step 2 of ADR 0387.
5. **Checked before the key, everywhere they are signed.**
   `check-packages.sh` allows the names the pinned recipes build
   (`PKGS_RECIPES`) beside this checkout's, on testing, rc, candidates and
   stable, never on a -nonfree channel; it makes both recipe folders
   absolute, as each recipe is read from `/`. `pkgs-publish` and both
   Promote paths (rc into candidates, a lock into stable) pass the pinned
   recipes (main's pin for Promote). The keyring check and every other
   check are unchanged.

## Consequences

- The recipes reach testing with the next green push to main; nothing on
  machines changes (same section, key and channels).
- The first run after this builds every pinned recipe (32 jobs, side by
  side); later runs build only recipes whose version moved.
- aarch64 is not built from the recipes yet (ADR 0387: after x86_64 is
  stable).
- Not yet in the menu: `apps.json` entries are step 3 of ADR 0387.
