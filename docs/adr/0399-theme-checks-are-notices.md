# 0399. A theme's checks are notices: worn lifted, never refused

- Status: proposed
- Date: 2026-12-31
- Builds on: ADR 0357 (films proven gapless), ADR 0378 (contrast after the Appearance choices), ADR 0381 (theme.toml, one readability bar)

## Context

Saman, 2026-12-31: the checks on a theme of his own annoyed him more than
they helped. Four things stood in the way of simply wearing a theme:

- `simurvan theme check` failed (exit 1) for any pair under 4.5:1 and for
  any film problem, so a theme that was only hard to read in one corner
  looked broken.
- A theme worn though it did not read was worn exactly as written: the
  faint words stayed faint, with only a notice.
- `[seed] changes nothing` was said as a warning on every check, though a
  seed that does nothing is harmless.
- The film check compared the theme's own film (`loop.mp4`) with every
  picture in `wallpapers/` that has no film of its own, so a theme whose
  film belongs to its first picture was told that pictures 2 to 4 are
  "not loop.mp4's first frame".

A sibling review found one more: the `fix:` said for Neovim's
`DiffDelete` still failed once worn. That pair draws danger on a soft
fill made from danger itself (danger over surface at 22 %, 14 % on a light
theme), and the lightness search held the fill as it was, so the colour it
gave (#FF8298) read 4.43:1 once the fill was drawn again from it.

## Decision

1. **What the check finds is a notice.** `simurvan theme check` exits 0
   when every theme it checks can be read, whatever pairs or films it
   notices, and says so in one line on stderr. A theme that cannot be
   read at all (its file does not parse, an override that could run)
   still fails. `--strict` fails on any notice too, for a theme's author
   or a pull request that adds a theme.
2. **Worn lifted.** A theme whose own words do not read is worn with
   them lifted: `Theme::lift_unreadable` runs the settle ADR 0378 uses
   for the Appearance choices on every word, fill under words and
   terminal colour, stepping each failing one in OKLCH lightness until it
   reads; the base, the surfaces and the border never move. A colour
   that reaches black or white with its pair still failing (black
   words on a dark ground: darker cannot read) is turned and stepped
   the other way until it reads. A fill under words (a selection) that
   its words fail moves itself when those words read on a surface: the
   surface holds the words, the fill reads under them (Night with a white
   selection gets a darker selection, never words that fail the raised
   surface). `theme apply`
   (with or without Appearance choices), `theme set` and the Themes
   room's try-on (`render --chosen`) all wear it lifted. A theme that
   reads is not touched (every built-in, tested), so nothing changes for
   them. `theme render` without `--chosen` still prints the theme as
   written, and `theme check --fix` writes the lifted colours into the
   author's file.
3. **Hints only on request.** Seeds that change nothing are said only
   with `theme check --verbose`, as a hint.
4. **A film's poster is the still it belongs to.** The theme's own film
   is compared with the theme's picture alone: `[background]`'s `path`,
   else the first wallpaper, and only when that picture plays it. A film
   for one picture (`backgrounds/loops/<stem>.*`) is compared with the
   pictures of that stem, as before.
5. **A fix is proven as worn.** Each `fix:` hint and each colour `--fix`
   writes is checked on the theme with that colour in it and every colour
   drawn from it drawn again; where it still fails, the search goes on in
   lightness on the theme as drawn, to the nearest colour that reads.

## Consequences

- A theme of one's own is never refused or swapped for being hard to read;
  it reads everywhere once worn, a little lighter (or darker) where it was
  faint. `strict = true` under `[theme]` in system.toml still wears the
  built-in of its name instead, for those who want that.
- Scripts that relied on `theme check` failing for low contrast pass
  `--strict` (the repository's own tests do).
- The other pictures of a theme with a film are no longer compared with
  it. The wallpaper layer still plays the theme's film behind a picture
  with no film of its own (unchanged).
- `DiffDelete`'s fix (and any pair whose ground is drawn from its words)
  reads once written.
