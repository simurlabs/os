# ADR 0354: theme.json v1, a theme of one's own over a built-in one

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0074 (the first frame is the base colour), ADR 0135 (reduce motion), ADR 0231 (English theme names), ADR 0251 (the Themes room), ADR 0252 (themes of one's own), ADR 0283 (a theme is a folder; seeds grow roles; strings are data)
- Changes: `crates/simurvan-theme/src/{manifest.rs,generate.rs,install.rs,motion.rs}` (new), `crates/simurvan-theme/src/lib.rs` (`resolve`, `resolve_in`, `is_builtin`, `is_theme_folder`, `own_name_ok`, `Theme::from_folder` reads `theme.json`), `crates/simurvan-cli/src/theme_manifest.rs` (new), `crates/simurvan-cli/src/main.rs` (`theme list|check|new|set|install|remove`), `crates/simurvan-cli/src/appearance_panel.rs` (`check_record`), `crates/simurvan-config/src/validate.rs` (the owner-only check counts `theme.json` folders), `shell/services/Themes.qml`, `crates/simurvan-cli/Cargo.toml` (`image`, PNG and JPEG only), `crates/simurvan-theme/tests/manifest.rs` (new), `crates/simurvan-cli/tests/cli.rs`, `tests/theme_manifest_test.sh` (new), `tests/shell_themes_test.sh`, `.github/workflows/ci.yml`, `docs/THEMES.md`, `docs/CONFIG.md`, `docs/CLI.md`

## Context

Moving, procedural wallpapers are coming (the next change: built-in
shaders drawn in the shell's own wallpaper layer). Before them a theme
needs a file that can say which background it wants, with numbers that
can be checked, and a version. `colors.toml` (ADR 0283) has no version,
and a person could not change a built-in theme without renaming it:
`own_name_ok` refused every built-in name. Other desktops copy a user
folder over the built-in one file by file, with no schema, no version and
no contrast check, so a broken theme reaches the screen.

## Decision

1. **`theme.json` v1** in a theme folder, beside or instead of
   `colors.toml`, which keeps working as it is (a folder with both reads
   `theme.json`). Fields: `schema` (1), `name`, `display_name`, `version`
   (semver), `author`, `variant`, `seed {accent, base, text}`, optional
   `colors` (any of the thirteen roles, kept exactly), `background` and
   `motion`. `background.kind` is `still` (an optional `path`,
   `wallpapers/<n>-<name>.jpg` inside the folder; without one, the base
   colour) or `shader`: a `shader` id from Simurvan's own allow-list
   (`lajvard-night`, `chini-tiles`, `abrisham-silk`), `params` each inside
   the shader's declared range (missing ones take its default), `intro
   {style, seconds ≤ 5}`, `period` (10–600 s) and `still_at` (0–period).
   A theme never brings GPU code of its own. `motion` holds `fps` (1–30,
   default 15), `scale` (0.25–1, 0.5), `battery_fps` (1–15, 5),
   `battery_scale` (0.25–1, ⅓) and `still_below_percent` (0–100, 20).
2. **Strict checks, every error with its field's path**
   (`background.params.speed: must be 0.25–2`): unknown fields, types,
   ranges, the name rule, plain words through `safe.rs` (display name,
   author), and contrast. The palette grows from the seeds through ADR
   0283's code; then text must read at **7:1** on base, surface and raised
   (text grown from its seed is lifted in lightness only until it does)
   and the accent at **4.5:1**, on top of everything `simurvan theme check`
   already holds a theme to. A manifest that fails is never half used.
3. **One's own over a built-in.** Built-ins are Simurvan's; one's own live
   in `~/.config/simurvan/themes/<name>/`. A theme of one's own may now
   take a built-in's name (only the earlier names stay refused) and is
   then worn **in its place**: `theme list` shows "yours, over Night",
   `--json` adds `over_builtin` and `fallback`. If it does not read or
   fails a check, the **built-in one is worn**, and why is said on stderr
   and kept in `~/.local/state/simurvan/theme-error.json` (under the XDG
   state home when set) for the shell to show; the note is cleared once
   that theme resolves cleanly. A broken theme with no built-in behind it
   is an error, as before. Never a broken desktop.
4. **CLI.** `theme list [--json]`; `set <name>` (kept as the Appearance
   choice and applied live through the existing apply path, no restart);
   `check <path|name>` (one's own checked as it is, never through the
   fallback; a `theme.json` path or folder works); `new <name> --from-seed
   #RRGGBB | --from-image <file>` (below); `install <folder | https:// or
   file:// git URL>`: a shallow clone with no prompt, then every file
   checked (only theme files: `theme.json`, `colors.toml`, `preview.png`,
   `README.md`, `LICENSE`, `wallpapers/<n>-<name>.jpg`, `override/<data
   app file>`; no symlink, nothing executable, no code-running ending,
   size caps, at most 64 files), the name rule, the whole theme valid;
   staged, then renamed into place; never over a theme that is there;
   nothing in it is run. `remove <name>` removes one's own only.
   `new` and `install` make a theme folder whole or not at all: refused
   when a folder or a single `<name>.toml` of that name is there, filled
   in a staging folder beside it, then renamed into place in one step, so
   a failure leaves nothing behind. `new --from` copies a `theme.json`
   theme as `theme.json`, and one's own file before any built-in of the
   same name. An earlier name (`shab`) finds one's own theme of the name
   it became. `version` follows SemVer 2.0.0 (pre-release and build
   included); a present but empty string is refused like any other bad
   one; a still without a `path` is the base colour even when the folder
   holds pictures (they stay the theme's, so a copy keeps them; only
   `picture_path` follows the manifest).
   Second review round (on 92736da7), each rule at its module boundary:
   - *Lookup and removal share one answer.* `own_source(dir, name)` says
     where one's own theme is (a folder holding `theme.json` or
     `colors.toml`, else the single `<name>.toml`); `own_in` reads it and
     `remove` deletes exactly it, after one rename out of the themes
     folder, so no half theme is ever looked up and a folder that holds no
     theme file is never touched. Removing the theme being worn applies
     at once what stands behind it.
   - *Install judges the copy, not the source.* `install::import` opens
     every file without following a link, checks it again through that
     handle (regular, not executable, within its size while it is read),
     writes it new as `0644`, then checks the copied tree, which must
     hold exactly the files checked. A source changed after the first
     look cannot bring anything else. A path part that is not UTF-8 is
     refused, never dropped before the allow-list.
   - *A copy is whole or nothing.* `new --from` fails when a picture or
     override cannot be copied, and the staged folder is thrown away.
   - *Names are canonical everywhere.* `theme check`, the fallback note
     and `remove`'s worn check use the theme's name now (`shab` is
     `night`); the fallback warning is said even with no state location,
     only keeping it needs one.
   - *A theme's health never costs other choices.* A kept Appearance
     record needs only a theme's *name* (`check_record`); a theme chosen
     now must be wearable (`check`). When the kept theme cannot be worn,
     `theme apply` wears system.toml's theme with the record's other
     choices and says why; an unrelated change keeps the record whole.
   - *One choice of the worn theme.* `worn_theme` (the page's theme when
     it can be worn, else system.toml's) is used by `theme apply`, every
     Appearance change, By hour and `theme remove`'s check of what is
     worn, so an unrelated change is worn and removing the theme shown
     after a fallback puts on what stands behind it.
   - *Root recognises the new format without reading it.* The owner-only
     check used under `sudo` (and by doctor) counts a folder holding a
     regular `theme.json` the owner owns, as it counts `colors.toml`.
   - *The Themes room re-renders by what the name stands for.* A cached
     render is dropped when the theme under its name was or is one's own,
     or the name left the list.
5. **Generator.** From one seed: the base takes the seed's hue at a fixed
   lightness (dark 0.20, light 0.97) with a little chroma, the text the
   far end of lightness in the same hue, the seed is the accent; every
   other role grows from those and every role is checked. From a picture
   (PNG or JPEG, shrunk to 96 px): `OKLab` k-means with five clusters
   started at lightness quantiles, so a picture always gives the same
   theme; the most vivid cluster holding at least 2 % of the pixels is the
   accent, the darkest gives the base its hue. A test grows 300 random
   seeds, dark and light, and every one passes.
6. **Moving wallpaper power rules, decided now** (Saman, 2026-12-28): on
   battery the wallpaper moves at 5 fps and ⅓ resolution; under 20 %
   battery, or with the power-saver profile, it shows its still frame.
   `motion::decide` is one pure function with a table test, most binding
   first: locked or idle → stopped; reduce motion, Still chosen, power
   saver → still; on battery under the threshold → still; covered or
   fullscreen → frozen; on battery → 5 fps at ⅓; on mains → 15 fps at ½.
   The wallpaper layer will only read its answer.
7. **Which look goes with which theme** (Saman, 2026-12-28 12:52): the
   `lajvard-night` shader is for Lapis, `chini-tiles` for Porcelain and
   `abrisham-silk` for Night. Built-in themes keep their still
   backgrounds in this change; the shaders and the built-ins' manifests
   come with the wallpaper layer.
8. **Plugins** get their own folder, `~/.config/simurvan/plugins/<id>/`,
   reserved here and designed in ADR 0355; nothing reads it yet.

## Consequences

- A person restyles Night by making `~/.config/simurvan/themes/night/`,
  and a mistake in it costs them only a warning.
- `own_name_ok` no longer refuses built-in names; config validation,
  `theme new` and the listing now allow them.
- One more dependency, `image` without default features (PNG, JPEG).

## Not done here

- The shell does not yet show a toast from `theme-error.json`; the file
  and the CLI warning are there for it.
- Built-ins are still embedded in the binary; reading them from
  `/usr/share/simurvan/themes/<name>/` is left for the wallpaper change.
