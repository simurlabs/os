# Import fixtures (ADR 0420)

Palettes and file lists that mirror themes in the public theme registry,
for `crates/simurvan-theme/tests/import.rs`. No picture or film is here:
the file lists (`files.txt`, one `<kind> <size> <path>` per line: `f` a
file, `x` an executable file, `l` a link, `s` a submodule) stand for them.

## Taken from a theme, with its licence

Each palette file is the theme's own at the commit the registry checked,
with its comment lines taken out and nothing else changed. Each theme is
MIT-licensed; its LICENSE, with the author's copyright notice, is beside
its palette.

| Fixture | Source | Licence | What it covers |
|---|---|---|---|
| `aetheria/` | https://github.com/JJDizz1L/aetheria at `dcf698e2a16226b8ec8b5a70fe8b1fd153daf0d7` | MIT; Copyright (c) 2025 Dizziee (its LICENSE beside it) | `colors.toml`: numbered colours only (color0 to color15) |
| `ayaka/` | https://github.com/abhijeet-swami/omarchy-ayaka-theme at `00ae286b3513894c7911498c6de1709650a72bc4` | MIT; Copyright (c) 2025 Abhijeet Swami (its LICENSE beside it) | `alacritty.toml`: a terminal file only, the oldest form |
| `blackturq/` | https://github.com/HANCORE-linux/omarchy-blackturq-theme at `144e57e6f9c8e3b04d267b0ee7866aa5b56a1233` | MIT; Copyright (c) 2025 HANCORE (its LICENSE beside it) | `colors.toml`: a film outside backgrounds/intros and loops |
| `forest-night/` | https://github.com/ForrestKnight/omarchy-forest-night-theme at `887697fc07d427840dae93c099e641f225486d27` | MIT; Copyright (c) 2025-2026 Forrest Knight (its LICENSE beside it) | `colors.toml`: the current colors.toml |
| `harbordark/` | https://github.com/HANCORE-linux/omarchy-harbordark-theme at `61547cacbf834bf2fb7ac11925cfc75e7c0b4033` | MIT; Copyright (c) 2025 HANCORE (its LICENSE beside it) | `colors.toml`: colors.toml with numbered colours beside the names |
| `one-dark-pro/` | https://github.com/sc0ttman/omarchy-one-dark-pro-theme at `0874b66bf30f4525442f55fc88a443ce56a7decf` | MIT; Copyright (c) 2025 Scott (its LICENSE beside it) | `colors.toml`: a key that is no colour (a border gradient) |
| `thegreek/` | https://github.com/HANCORE-linux/omarchy-thegreek-theme at `b6754c11c81778f2748ce00308c2391cc875a1d1` | MIT; Copyright (c) 2025 HANCORE (its LICENSE beside it) | `colors.toml`: a light theme |

`blackturq/files.txt` is the file list the registry records for that
commit, with invented sizes and one picture renamed (`mark-wp.png`, whose
real name carries the registry's own project name).

## Made for these tests

- `two-modes/`: a `theme.toml` with `[dark.colors]` and `[light.colors]`,
  in the form the registry's own documentation gives (no listed theme has
  both modes yet); its colours are invented.
- `supertheme/`: a `theme.toml` with the sections a listed supertheme
  adds (`[hyprland]`, `[terminal]`, `[bar]`, `[desktop]`, `[lock]`,
  `[windows]`, `[icons]`, `[cursors]`, `[shell]`, `[browser]`) and a file
  list with a shader, a script, a link, a submodule, icons, cursors, fonts
  and a sound; its colours and files are invented.

`expected/` holds what the import makes of each (golden; see the test).
