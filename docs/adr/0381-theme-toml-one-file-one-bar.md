# ADR 0381: theme.toml: one file, one readability bar, a theme worn as written

- Status: proposed (2026-12-30; phase 2 of the theme work, from the theme review of 2026-12-30 and its proposal; Saman's bar: "much simpler and more stable than now", as much freedom as any theme folder, but data only and always readable)
- Date: 2026-12-30
- Builds on: ADR 0231 (themes with English names), ADR 0237 (every app follows the theme), ADR 0252 (one's own themes), ADR 0283 (a theme is a folder grown from a few seeds), ADR 0354 (theme.json), ADR 0355 and 0357 (moving backgrounds, films)
- Changes: `crates/simurvan-theme/src/spec.rs` (new), `crates/simurvan-theme/src/readability.rs` (new), `crates/simurvan-theme/src/lib.rs`, `manifest.rs`, `install.rs`, `crates/simurvan-cli/src/theme_spec.rs` (new), `crates/simurvan-cli/src/main.rs`, `theme_manifest.rs`, `crates/simurvan-config/src/model.rs`, `validate.rs`, `config/system.example.toml`, `docs/THEME-SPEC.md` (new), `docs/THEMES.md`, `docs/CONFIG.md`, `docs/CLI.md`, `crates/simurvan-theme/tests/theme_toml.rs` (new), `crates/simurvan-theme/tests/manifest.rs`, `tests/theme_toml_test.sh` (new)

## Context

A theme could be written two ways, `colors.toml` (ADR 0283) and
`theme.json` (ADR 0354), with different rules: `theme.json` lifted text to
7:1 and refused a theme below it, `colors.toml` held words to 4.5:1. The
"three colours" a theme was said to need were nowhere to be seen: every
built-in names every colour, and the seeds in Lapis', Night's and
Porcelain's `theme.json` changed nothing (TH-6, TH-10). A theme of one's
own that failed the check was not worn at all; a built-in was, and the
reason went to a file nothing showed. The author never saw their theme
with the problem marked, nor what to change. There was no written
contract for what a theme file may hold, so nothing promised a theme made
today would read the same later.

## Decision

1. **One file, `theme.toml`, schema 1**, written down in
   `docs/THEME-SPEC.md`, which is the contract: every key, the 13 roles
   and what each colours, the terminal's sixteen, `[shape]`,
   `[background]` and `[motion]`, what is grown when left out, the
   readability rule and the stability rule. A folder holding `theme.toml`
   is read from it before `theme.json` and `colors.toml`.
2. **A name and three seeds are a whole theme.** `display_name` is made
   from the name, `variant` from whether the base is lighter than the
   text, the shape is Simurvan's own. Everything left out is grown by
   the same derivation and settled by the same loop as `colors.toml`'s
   `[seed]` (`seed::colors`, `seed::terminal`, `settle`), so the two never
   drift. A value written is kept exactly. With no `[seed]`, `[colors]`
   names all 13 roles and the terminal may be left to grow from them.
   `[shape]` takes any of its keys.
3. **`[background]` and `[motion]` are `theme.json`'s tables**, read by
   the same reader (`manifest::read_look`) into the same values, with the
   same field paths in errors. Without `[background]` a theme keeps its
   folder's first picture, as `colors.toml` does.
4. **The old files keep reading exactly as before, and are deprecated.**
   `simurvan theme migrate <name | folder>` writes the same theme as
   `theme.toml` beside the old file: the author's written values kept,
   seeds kept, and every colour that would grow differently written as
   it is, until the new file has the very same colours, shape and look.
   It is written (atomically) only after all nineteen app files are
   rendered and found the same byte for byte; a test proves this for
   every built-in, a seeded `colors.toml` and a `theme.json` theme with
   and without a picture.
5. **One readability bar for every format.** Every pair of words on a
   ground reads at 4.5:1. Body text at 7:1 on base, surface and raised
   earns the "high readability" badge, said by `theme check` and in the
   Themes room's list; `theme.json` no longer refuses a theme below it.
   Text grown from a `theme.json` seed is still lifted toward 7:1, so
   those themes render as before.
6. **`simurvan theme check` says what to do.** For every failing role
   pair: the pair ("muted on raised"), where it is drawn (the shell, the
   terminal, Neovim, GTK, btop…), the measured and the needed ratio, and
   the nearest change in OKLCH lightness only that makes it read
   (`colors.muted #4A524D -> #87908B`). The pairs are the very ones the
   check and the settling use, in the same order (`readability::pairs`
   now feeds `contrast_pairs`), so what it says is what it decides.
   `--fix` writes those changes into the theme's own `theme.toml` only,
   line by line so comments stay, atomically, again until nothing more
   can be fixed; `--dry-run` prints the file instead. It warns when a
   `[seed]` changes nothing because every role is written (TH-6), and when
   a written base differs from the seed's (TH-10).
7. **A theme that does not read is worn as written, with a notice.** When
   one's own theme reads but fails the check, grown colours are settled
   as before, the author's are kept, and it is worn; `theme apply` says
   the worst pair ("Forest Night: muted on raised is 3.9:1 in the shell,
   needs 4.5:1"), keeps it in `theme-error.json` (`"using": "yours"`),
   and shows it once as a notification when it is new. The Themes room
   offers it with its notice; `theme install` installs it with a warning.
   `strict = true` under `[theme]` in system.toml keeps the earlier
   behaviour: not worn, the built-in of its name instead (or an error).
   A theme that does not read as a file (a bad key, a film outside the
   folder) still gives way to the built-in, as before. Built-in themes
   always pass; their tests hold them to it.

## Consequences

- An author starts from three colours and adds only what they want to
  pin; nothing they write is ever moved, and the check tells them, in
  their own colours' names, what to change and to what.
- One bar: a `theme.json` theme with text at 6:1 is no longer refused.
- A person can wear a theme that reads poorly in places; they are told,
  each time it changes, and can mend it with one command. Those who need
  the guarantee turn on `theme.strict`.
- `theme.strict` is read at each apply; with no system.toml, it is off.

## Not done (later phases)

- The built-in themes stay `colors.toml` (and `theme.json` for Night,
  Porcelain and Lapis) for now. Converting them touches the embedded
  files, the package's staging and its tests, and every test that writes
  a built-in's text as a `colors.toml`; the migration test already proves
  each converts byte for byte, so the change is mechanical.
- `apps/` per-app looks as data (phase 3), the theme index and the
  Gallery tab (phase 3), `theme preview` and `theme pack`.
- Re-checking after accent presets and Glass (ADR 0378) and the lock and
  shared atomic write around apply (ADR 0380) are their own changes.
