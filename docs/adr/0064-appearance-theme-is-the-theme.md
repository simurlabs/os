# 0064. `appearance.theme` in system.toml is the theme

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (CR-14)
- Date: 2026-12-07

## Context

`system.toml` has had `appearance.theme` since its first schema, and
`simurvan config check` accepted any non-empty string there. Nothing read
it: `setup-user` took the theme from `SIMURVAN_THEME` (default `chini`),
and `simurvan theme render` defaulted to `chini`. So `theme = "lajvard"`
did nothing, and a typo such as `theme = "lajvrad"` passed the check and
had no effect either. That breaks the config's promise that a typo never
silently turns into a default.

## Decision

1. `appearance.theme` must name a built-in theme (`simurvan theme list`).
   Any other name is an error diagnostic, so `config check` fails and
   `simurvan update` (which refuses an invalid config) says so.
2. `simurvan theme render` without `--theme` renders `appearance.theme`
   from the caller's `system.toml`; with no `system.toml`, the default
   theme (`chini`). A `system.toml` that is not valid is said on stderr
   and nothing is rendered (exit 1); it is never rendered as the default.
3. `setup-user` renders the theme files without `--theme`, so they follow
   `appearance.theme`. `SIMURVAN_THEME` still overrides it, for
   screenshots and tests. A theme that is not built in stops `setup-user`
   before it writes any theme file.
4. A changed `appearance.theme` reaches the apps when `setup-user` runs
   again (`/usr/share/simurvan/bin/setup-user`, as the user); it never
   overwrites a file the user owns.

## Consequences

- The theme a person writes in `system.toml` is the theme they get, and a
  typo is a `config check` error naming the built-in themes.
- `simurvan-config` depends on `simurvan-theme` for the list of built-in
  names, so the list has one source.
- Not done here: applying a changed theme without re-running `setup-user`
  (for example at each login). That is a separate decision.
