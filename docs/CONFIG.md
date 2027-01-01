# system.toml reference (schema_version 1)

Location: `$XDG_CONFIG_HOME/simurvan/system.toml`, else
`~/.config/simurvan/system.toml`. Create it with `simurvan config init`,
validate with `simurvan config check`. A full example lives in
[config/system.example.toml](../config/system.example.toml).

`simurvan update` reads one file (ADR 0096): `--file` (a named file that
is not there stops the update, exit 3); under `sudo`, the
invoking person's; run by root with no person behind it (root's services:
hardware-later, apps-online, the display fallback), only the machine's
**`/etc/simurvan/system.toml`** (root-owned, a regular file, not a link;
none is made, and without it these runs take a snapshot and keep the
retention snapper has). A file read for another account must be a regular
file of its owner, at most 256 KiB, reached directly or through links that
all belong to that owner (a stow or chezmoi dotfile link, ADR 0149); a link
to anyone else's file is refused. One that cannot be used is
a warning and the update goes on with a snapshot and the machine's
retention.

Unknown keys are **errors**. Every section is optional except `schema_version`.

Applied today: `appearance.theme`, `appearance.reduced_motion`,
`update.snapshot_before_update`, `update.keep_snapshots` and a
`[[project]]`'s `name`, `path` and `icon` (the Project Rail). Every key
marked **not applied yet** is validated but read by nothing until phase 2
(ROADMAP), or phase 4 for a project's other keys; set off its default,
`simurvan config check` and `simurvan doctor` warn `not applied yet: …` and
name where that setting lives today (audit RC-5, audit RX-CL-3).

| Key | Type | Default | Rule |
|---|---|---|---|
| `schema_version` | int | required | must be `1` |
| `system.timezone` | string | unset | IANA zone (`Asia/Tehran`, `UTC`, `CET`); **not applied yet**: `sudo timedatectl set-timezone <zone>` |
| `system.locale` | string | `en_US.UTF-8` | non-empty; **not applied yet**: `sudo localectl set-locale LANG=<locale>` |
| `system.keyboard_layouts` | [string] | `["us"]` | ≥1, XKB names; duplicates warn; **not applied yet**: the `input` section below |
| `appearance.theme` | string | `sunset` | a theme `simurvan theme list` gives (built-in, installed or your own, ADR 0418); applied at the next login (ADR 0080), or at once by `setup-user` (ADR 0064) |
| `appearance.font` | string | `JetBrains Mono` | non-empty; **not applied yet**: the terminal's font is in `~/.config/foot/foot.ini` |
| `appearance.font_size` | int | `11` | 6–32; **not applied yet**: `~/.config/foot/foot.ini` |
| `appearance.gaps` | int | `6` | 0–64; **not applied yet**: the `look` section below |
| `appearance.reduced_motion` | bool | `false` | `true`: nothing moves in the shell and Hyprland animates no window, from the next login (the session exports `SIMURVAN_REDUCED_MOTION=1`, ADR 0135). The login screen, before anyone logs in, follows the machine's `/etc/simurvan/system.toml` (root-owned; none is made) from its next start |
| `keybindings.modifier` | `super`/`alt` | `super` | **not applied yet**: the `keys` section below |
| `keybindings.overrides` | table | `{}` | `"action.id" = "MOD+Key"`; one key, ≥1 modifier, no chord used twice; **not applied yet**: the `keys` section below |
| `apps.terminal` / `editor` / `browser` | string | `foot` / `nvim` / `chromium` | non-empty; **not applied yet**: the desktop's keys read the `apps` section (ADR 0028, below) |
| `update.channel` | `stable`/`rc`/`edge` | `stable` | **not read**: the channel is chosen in the menu's Channel page or with `simurvan channel set` (ADR 0374); `testing` and `nightly` read as `edge`; any channel but `stable` warns so |
| `update.snapshot_before_update` | bool | `true` | `false` warns |
| `update.keep_snapshots` | int | `10` | 1–100; how many updates keep their snapshots (each update is a pre and a post snapshot); snapper's own limits are not changed (ADR 0103) |
| `[[project]].name` | string | required | `a-z0-9-`, 1–32, unique |
| `[[project]].path` | path | required | absolute or `~/…` |
| `[[project]].terminals` | [string] | `[]` | non-empty entries; **not applied yet**: opening a project starts one terminal in its folder |
| `[[project]].open_editor` | bool | `false` | **not applied yet** |
| `[[project]].browser_profile` | string | unset | **not applied yet** |
| `[[project]].icon` | string | unset | icon name, `a-z0-9-`, 1–48; unset shows the initial |

## The desktop's sections (ADR 0028)

`system.toml` is not read by the desktop yet (phase 2). The desktop reads
its settings in sections, each from three layers, always in this order; a
later layer wins:

| Layer | Path | Written by |
|---|---|---|
| system | `/usr/share/simurvan/hypr/<section>.lua`, `/usr/share/simurvan/shell/settings/<section>.json` | the `simurvan` package; sealed by `MANIFEST.sha256` |
| machine | `/etc/simurvan/<section>.lua` / `.json`, `keyboard.lua` | the installer (`keyboard.lua`), `simurvan machine detect` at every boot (`monitors.lua`, `env.lua`, `machine.txt`, and `bar.json`'s date from the time zone: the Persian date only in `Asia/Tehran`, ADR 0138), the admin |
| user | `~/.config/simurvan/<section>.lua` / `.json` | you; first login places short commented stubs, nothing rewrites them |

Hyprland sections, in load order: `monitors`, `env`, `input`, `look`,
`apps`, `autostart`, `rules`, `keys`. Shell sections (JSON, key by key,
keys starting with `//` are comments): `bar`, `panels`. A missing file is
skipped; a broken one is reported and the rest still loads.
`~/.config/hypr/user.lua` is still loaded last.

A file `simurvan machine detect` wrote starts with its marker line; remove
that line and detection leaves the file alone. `simurvan doctor` lists the
layers (`layers`) and the default apps (`apps`).

| Section | Holds | Example in the user layer |
|---|---|---|
| `monitors` | one `hl.monitor` per screen, scaled from its real size; `simurvan monitors apply` on start, hot-plug and reload changes only the scale, at the mode the screen has (a screen beside it moves to stay beside it, ADR 0150), and never a screen you gave a rule in `~/.config/simurvan` (`--skip`); with the lid closed and another screen on, the laptop's own panel is off, back when the lid opens or the other screen goes (ADR 0160) | `hl.monitor({ output = "eDP-1", mode = "2560x1600@165", position = "0x0", scale = 1.25 })`; `simurvan.monitors.auto = false` to scale no screen; `simurvan.monitors.lid = false` to keep the panel on with the lid closed |
| `env` | environment: cursor, Wayland for Qt, GTK and Electron, `EDITOR`; in the machine layer, GPU fallbacks for Hyprland itself (the cursor on VMware's `vmwgfx`). What apps need there (software rendering) is in `/etc/simurvan/client.env`, never here: it would reach Hyprland too (ADR 0036) | `hl.env("EDITOR", "hx")` |
| `input` | keyboard (US English alone by default; the installer's layout first, Persian after it only when installed in `Asia/Tehran`, Alt+Shift only with two layouts or more: ADR 0030, 0078), key repeat, touchpad | |
| `look` | gaps, layout, decoration | |
| `apps` | `simurvan.apps`: `terminal` foot, `launcher` fuzzel, `files` Nautilus, `browser` Chromium, `editor` Neovim in foot | `simurvan.apps.browser = "firefox"` |
| `autostart` | what starts with the desktop: hypridle (the user service `simurvan-hypridle.service`, restarted when it dies, never given up during a session, and a crash said in a notification; ADR 0132, ADR 0158), the shell, mako, hyprsunset, the polkit agent | |
| `rules` | window rules | |
| `keys` | the keys of [KEYBINDINGS.md](KEYBINDINGS.md); they open `simurvan.apps` | your own `hl.bind(...)` |
| `bar` (JSON) | the clock: `clock_date` (`true`/`false`, the date beside the time) and `clock_hours` (`24` or `12` with AM/PM), set by a middle click on the clock or the menu's Bar page, which write them into your layer (ADR 0353; without them the older `clock` Qt format and `"date": "none"` still apply); the date's calendar (`date`: `gregorian` or `jalali`), workspace count | `{ "clock_date": false, "clock_hours": 12 }` |
| `panels` (JSON) | the quick-settings panels (width) | |
| `wallpaper` (JSON) | the moving wallpaper (ADR 0355): `motion` (`moving` or `still`) and `reduce_on_battery` (`true`: on battery 5 fps at a third of the resolution, the still under 20 %) | `{ "motion": "still" }` |

Files and links opened from other apps follow the XDG defaults set at
first login in `~/.config/mimeapps.list` (folders: Nautilus; web pages:
Chromium; text: Neovim), and the terminal is the first of
`~/.config/xdg-terminals.list` (foot until you choose). Change them in
the menu's Default apps or with `simurvan defaults set KIND APP` (ADR
0259), which set every file type of a kind at once; the keys follow. Chromium
is not on the ISO: `simurvan-apps-online.service` installs it on the first
boot with internet; until then `MOD+B` shows a notification.

## Themes and motion (ADR 0354)

- Your themes: `~/.config/simurvan/themes/<name>/` (`theme.toml`, the
  contract in docs/THEME-SPEC.md; `theme.json` or `colors.toml` from
  before still read). A folder with a built-in theme's name is worn in its
  place; when it does not read the built-in one is worn and the reason is
  kept in `~/.local/state/simurvan/theme-error.json`, one note per theme
  by its name (`theme`, `using`, `error`, `check`).
- `[theme] strict` (ADR 0381, default `false`): a theme of your own that
  reads but fails `simurvan theme check` is worn, its faint words lifted
  until they read (ADR 0399), and its worst pair is said and kept in `theme-error.json` (`"using": "yours"`,
  `notice`; one note per theme, by name, ADR 0417) and shown once as a notification. `strict = true` wears the
  built-in theme of its name instead (or refuses one with no built-in
  behind it), as before.
- Reserved: `~/.config/simurvan/plugins/<id>/` (ADR 0355, not read yet).
- A theme's `motion` block sets the moving wallpaper's defaults: `fps`
  (15), `scale` (0.5), `battery_fps` (5), `battery_scale` (⅓),
  `still_below_percent` (20). Under that battery level, or with the
  power-saver profile or reduce motion, the still frame shows.

