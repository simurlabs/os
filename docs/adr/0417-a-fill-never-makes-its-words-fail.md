# 0417. A fill never makes its words fail; a theme's notice is shown once

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0235 (the editor's colour scheme: its diff and search fills), ADR 0381 (decision 7: the notice kept in `theme-error.json`), ADR 0399 (worn lifted)
- Builds on: ADR 0378 (contrast as drawn, Glass included)

## Context

Saman, 2027-01-01, on his own Tokyo Night: every time he picked a theme a
notification came up, "Theme lifted to read: Tokyo Night: DiffDelete is
4.0:1 in Neovim, needs 4.5:1 …". He saw it with other themes too.

**Why DiffDelete failed.** The check measured the right pair: Neovim
draws `DiffDelete` (and `GitSignsDeleteInline`) as danger on the diff
line's fill, and that is the pair it holds to 4.5:1. The colours were not
the problem either: Tokyo Night's red (#FF757F) reads at 5.8:1 on its
buffer (#222436). The fill was: `nvim::palette` drew `diff_delete` as
`render::soft(danger)`, 22 % of danger over the surface (14 % on a light
theme), whatever the danger. A fill made from the words' own colour is
lighter (on a dark theme) in the words' direction, so it eats their
contrast: 5.8:1 on the buffer became 4.08:1 on the fill. Every dark
palette with a red between about 4.5:1 and 7:1 failed the same way
(measured with `simurvan theme check` on eight well-known palettes: six
failed `DiffDelete`, at 3.32–4.48:1). The same construction had two more
cases: the search match and the diff's changed words (`search`,
`diff_text`: 34 % of warning or blue under the text, 26 % on a light
theme) failed on palettes whose text reads far above 4.5:1 on the
buffer (Search 4.21–4.38:1 on three of them); the shell's danger and turquoise tiles
(`danger_soft`, `turquoise_soft`) and Zed's status backgrounds are the same
`soft()`, held to 4.5:1 only for the built-in themes by a test. Only the
diagnostics' messages had a fill made fainter until its words read
(`nvim::tint`), with a floor that could still fail and a plain contrast
that ignored Glass. ADR 0399's lift and `--fix` had grown a second search
(`readability::verified`) to chase a danger that reads on a fill that is
redrawn from it.

**Why it fired on every choice.** `theme_manifest::note` (called by
`load_theme` for every command that wears a theme: the Themes room's
try-on, `theme apply`, `theme still`) kept one note in
`theme-error.json`, the last theme's, and showed a notification whenever
that file's text changed. Two themes of one's own that fail, tried on or
chosen in turn, overwrite each other's note, so every switch was a new
note and a new notification.

## Decision

1. **A fill is drawn so its words read.** `render::fill(t, hue, words,
   share)` lays `hue` over the surface at `share` hundredths and makes it
   fainter, two hundredths at a time, until every one of `words` reads on
   it as drawn (`drawn_contrast`, Glass included). With none of `hue` left
   it is the surface, so words that read on the surface read on their
   fill, by construction: a fill never makes its words fail.
2. Three fills, by the words drawn on them: `render::soft(t, c)`, 22 %
   of `c` (14 % light) under `c` and the text: the diff's deleted line,
   the diagnostics' messages (`nvim::tint` is gone), the shell's danger
   and turquoise tiles; `render::soft_under_text(t, c)`, the same share
   under the text alone: the diff's added and changed lines, the
   debugger's stopped line, Zed's status fills, the browser's finished
   download; `render::strong(t, c)`, 34 % (26 % light) under the text:
   the search match and the diff's changed words.
3. A fill whose words already read is drawn exactly as before: no
   built-in theme's files change.
4. **The check stays honest.** What fails now fails because the theme's
   own colours do not read (a muted that does not read on raised, a red
   that does not read on the buffer); `simurvan theme check` says it as
   before, and the lift still lifts it.
5. **One note per theme.** `theme-error.json` keeps one note per theme
   of one's own, by name. A note is shown as a notification when it is
   new or changed for its theme, never again on a switch; it is cleared
   when its theme reads or is gone. A file from before (one note) is read
   as its theme's. A command changes the file holding `theme-error.lock`
   beside it from the read to the write, so two at once (`theme render`
   and `theme still`) never drop each other's note.

## Consequences

- Tokyo Night's own palette, and a theme of one's own like Saman's, pass
  `simurvan theme check` with no notice, so no notification comes at all.
- A theme whose own colours do not read is said once per theme, not on
  every switch.
- `tests/fills.rs` holds decision 1 over every built-in with its status
  colours moved through lightness; `tests/theme_toml_test.sh` holds
  decision 5.
