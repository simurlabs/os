# 0080. The theme is applied again at each login, only where it changed

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0064](0064-appearance-theme-is-the-theme.md) decision 4 (a
  changed `appearance.theme` reached the apps only when `setup-user` ran
  again) and its "Not done here" consequence

## Context

The desktop's colours come from six files that `simurvan theme render`
generates in the person's home: `~/.config/hypr/simurvan-theme.lua`,
`hypr/hyprlock.conf`, `simurvan/theme.json` (the shell), `foot/simurvan-theme.ini`,
`fuzzel/simurvan-theme.ini` and `mako/simurvan-theme`. Hyprland, the
shell, hyprlock, foot, fuzzel and mako read them when they start. Each
file's first line says it is generated, not to be edited, and that
"changes are overwritten when the theme changes".

Only `setup-user` writes them (`system/usr/share/simurvan/bin/setup-user`,
lines 71-77), and it runs at two moments: once at install
(`crates/simurvan-install-core/src/steps.rs`, step 9, `runuser -l <user> -c
setup-user`), and when the person runs it by hand. The package's upgrade
hook runs it only as `setup-user --drop-desktop-start`
(`packaging/simurvan/simurvan.install`, `drop_desktop_start`), which writes
no theme file. The desktop session (`bin/session`) never calls it. So:

- `appearance.theme = "lajvard"` in `system.toml` (ADR 0064) changes
  nothing until the person learns to run `setup-user`; the next login is
  still Chini.
- A Simurvan update that changes a theme's colours or what a renderer
  writes (a new token, ADR 0074's `COMPOSITOR_NIGHT`) never reaches an
  installed system: its files stay as the installer wrote them, and a
  shell that expects a new key in `theme.json` reads a file without it.

What a fix must hold to:

1. Nothing between the password and the desktop gets slower or shows
   anything (ADR 0074's gate, ADR 0040's one night, no black frame).
2. Idempotent: a login where nothing changed writes nothing.
3. A person's edit is never lost silently, and their own files
   (`hyprland.lua`, the user layer of ADR 0028, `foot.ini`, `mako/config`,
   `fuzzel.ini`, `system.toml`) are never touched.
4. A bad `system.toml` never stops a login.

## Decision

1. **At each login, before the desktop starts.** `bin/session` runs
   `simurvan theme apply` before it starts Hyprland, beside the client
   environment (ADR 0036: `client-env --gpu` and `--push`), and waits for
   it before `exec`. It is bounded (`timeout 2`). Its output goes to the
   journal (`journalctl -t simurvan-theme`), never to the console. A
   failure, the bound or a `system.toml` that is not valid never stops the
   login: the files stay as they were, and the reason is in the journal.
2. **Only the six generated files.** `simurvan theme apply` renders every
   target for one theme: `--theme`, else `appearance.theme` (ADR 0064
   decision 2). The theme and all six texts are made before any file is
   written; an unknown theme or an invalid `system.toml` writes nothing
   (exit 1).
3. **Only where the theme's output changed.** simurvan keeps what it last
   wrote to each file as a SHA-256 in
   `$XDG_STATE_HOME/simurvan/theme-applied` (one `target<TAB>sha256` line
   each). A file is written only when the theme's text for it differs from
   that record, or when the file is missing. A login where neither the
   theme nor the renderer changed reads that one record, checks the six
   files exist, and writes nothing. When the file already holds the new
   text, only the record is written, never the file (its time stays).
4. **An edit is kept until the theme changes, then kept aside.** A file
   whose bytes differ from the record was changed by someone else. It is
   left alone at every login while the theme's text for it is unchanged.
   When the theme's text changes, the file is written as its first line
   has always said, and the changed copy is kept beside it as
   `<file>.bak`, named in the journal. A file with no record (written
   before this decision) counts as changed when it differs from the new
   text: its copy is kept once.
5. **`setup-user` writes all six, and records them.** It calls
   `simurvan theme apply --force` (decision 4's `.bak` rule included)
   instead of six renders: ADR 0064 decisions 3 and 4 are unchanged, and
   `SIMURVAN_THEME` still overrides `appearance.theme` there, for
   screenshots and tests, until the next login, which follows
   `appearance.theme` again.
6. Running apps are not restarted or reloaded: a change made during a
   session reaches the desktop at the next login, or at once through
   `setup-user` as before. Switching the theme of a running desktop is a
   separate decision.

## Alternatives

- **Run `setup-user` at each login.** It also runs `config init` (a
  deleted `system.toml` comes back at every login), places the user's
  files, and rewrites all six theme files with an fsync each: an edit is
  overwritten at every login, every login writes, and it runs about
  ten processes in a row on the way to the desktop. Rejected.
- **Render and write all six at each login.** Six fsyncs on every login
  (slow on a busy or rotating disk) and edits overwritten every time.
  Rejected.
- **Compare the new text with the file itself, no record.** Idempotent,
  but an edited file would differ at every login and be overwritten at
  every login. The record is what tells "simurvan's text is stale" from
  "the person changed it". Rejected.
- **After Hyprland starts, in the background.** Hyprland and the shell
  read the old files first: the first frames in the old theme, then a
  switch. Rejected: before the desktop, or not at all.
- **A systemd user path unit on `system.toml`.** Applies mid-session to
  apps that read their files only at start, and adds a unit to the login's
  ordering for no gain at the login itself. Left for the decision on
  switching a running desktop (decision 6).
- **Hyprland and the shell read `system.toml` themselves.** The renderer
  (one Rust model, WCAG-checked) would be repeated in Lua and QML.
  Rejected.

## Consequences

- `appearance.theme` is the theme from the next login on, without
  `setup-user`; a Simurvan update that changes a theme reaches every
  person at their next login.
- A login where nothing changed costs one `simurvan` process (reading
  `system.toml`, rendering six texts in memory, one small record, six
  `stat`s), run while `client-env` runs: nothing is drawn, and the time
  from Return to the desktop is measured by the ISO E2E install job (the
  run's `E2E-TIME enter-to-desktop`) as before.
- The first login after the update that brings this decision rewrites the
  files that are stale and keeps each one that differed as `.bak` once
  (there is no record yet to tell an edit from an older renderer).
- Tests: `simurvan theme apply` in `crates/simurvan-cli/tests/cli.rs`
  (idempotent, record, edits kept and set aside, nothing written on a bad
  theme or config); `tests/theme_login_test.sh` (a changed
  `appearance.theme` reaches the files through `bin/session`, before
  Hyprland); `tests/client_env_test.sh` (the session's order and journal
  tag); the ISO E2E install job (a stale file from before this decision is
  applied at the real login, the copy kept, nothing else rewritten).
