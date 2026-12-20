# Visual language

## Night (the default, ADR 0186)

The login's night carried onto the desktop: one night from the firmware's
logo to your work. Night #1A1D24, saffron #D9B66C for what is lit and
chosen, parchment text, firuze for the second voice, clay for what cannot
be undone. **Every corner is square** (ADR 0185): the bar, the panels, the
menu, every control; application windows square under a 2 px border.

- **The bar** (ADR 0187): one square strip along the bottom edge. Every
  part opens its own panel right above it, on the shell's surface like the
  menu (ADR 0246); every panel has a key.
- **The Simurvan menu** (ADR 0188, its own look since ADR 0245):
  SUPER+Space, or the bar's Simurgh. One square card in the middle of the
  screen, edged by the theme's 1 px hairline (ADR 0248), or like the windows' border when Appearance says so (ADR 0249), and one soft shadow, the desktop only lightly
  dimmed: a strip of tabs (Apps, Settings, Switches, Install, Power), a
  greeting, the search, your most used apps and live tiles. Inside the
  shell, only the outer corners are square: tiles, fields and tabs are
  softly rounded, numbers in tabular figures, no monospace, no capitals.
- **Nothing sends you to a file.** Every setting the bar or the menu
  reaches is a panel; Monitors tries a change for 15 s before it is kept
  (ADR 0189).

Porcelain, below, stays as the light theme.

# Porcelain

![Porcelain concept (AI-generated mood image, not a screenshot)](assets/chini-concept.png)

Simurvan does not look like a tiling setup with a status bar, and it does
not imitate another desktop system. Its language comes from Persian blue-and-white
porcelain (*porcelain*) and cobalt tilework (*kashi*): milky glaze, cobalt ink,
a thread of turquoise, and geometric patterns.

## Five signature elements

1. **No dock.** The screen belongs to your work. (Since ADR 0187 the
   island is a slim square bar along the bottom edge.)
2. **Project Rail** (left edge). A slim porcelain strip of project icons.
   It is 6 px wide at rest and opens to 64 px while `SUPER` is held or on hover.
   The active project sits on an `accent_soft` chip with a cobalt icon.
   `SUPER+P` opens the full switcher.
3. **Context Island** (bottom center), replaced by the bar (ADR 0187):
   one floating pill held everything a bar would: project name, git branch,
   focus mode, network, battery, clock.
4. **Every project has its own wallpaper tint.** The wallpaper is a girih
   pattern at 4% opacity, seeded from the project name, so each project
   feels different. The pattern lives only in the wallpaper; it is never used
   for icons.
5. **Hold `SUPER` to see the keys.** After 400 ms, every visible element shows
   its shortcut as a small porcelain chip. This is how the system teaches.

## Icons

Icons are always the real symbol, never a pattern or a tile.

- One line-icon family everywhere (shell, palette, settings): 24 px grid,
  1.75 px stroke, round caps and joins, no fills except active states.
- Color: `subtext` at rest, `accent` when active or focused.
- Status icons (network, battery, git branch, focus, clock) follow the
  Context Island style in the concept image.
- Projects pick an icon by name in `system.toml` (`icon = "code"`); without
  one, the rail shows the project's initial in the same stroke style.
- Candidate base set: Lucide (ISC license); final choice recorded as an ADR
  before phase 3.

## Window surfaces

- Tiled by default, drawn as cards: `radius_window` 14 px, soft shadow,
  no border.
- Focused window: 2 px cobalt "glaze" ring and a slightly deeper shadow.
- Unfocused windows: surfaces dim 4%; never blurred (blur costs GPU and
  readability).
- Gaps: 6 px (configurable 0–64).

## Command palette

A centered porcelain sheet, 640 px wide. Results are grouped (Apps, Projects,
Files, Actions, Settings), every row shows its shortcut on the right, and the
selected row uses `accent_soft`. A preview pane opens on the right for files
and windows.

## Themes

| Token | Porcelain (light) | Lapis (dark) | Use |
|---|---|---|---|
| base | `#F6F3EC` | `#0C1430` | desktop |
| surface | `#FFFDF8` | `#131D3F` | windows, palette |
| raised | `#ECEFF5` | `#1B2752` | inputs, hover |
| border | `#D6DCE8` | `#2B3B6E` | hairlines |
| text | `#13203F` | `#EEF1F8` | primary text |
| subtext | `#46536E` | `#B6C0DC` | secondary text |
| muted | `#5D6785` | `#8E9AC0` | hints |
| accent | `#1D44C2` | `#86A8FF` | cobalt: focus, links, primary |
| accent_soft | `#DCE6FB` | `#22346E` | selection |
| turquoise | `#0A6E6D` | `#4FD1C5` | firuze: projects, secondary |
| success | `#23774A` | `#62D394` | |
| warning | `#9A5B00` | `#F2B54A` | |
| danger | `#B3261E` | `#FF8577` | |

Every text token reaches **WCAG AA 4.5:1** on base, surface and raised. This
is enforced by tests in `crates/simurvan-theme`; a theme that fails does not
build.

## Type

- UI: Inter for Latin, Vazirmatn for Persian/Arabic script. RTL is a
  first-class layout direction, not an afterthought.
- Mono: JetBrains Mono.
- Scale: 11 / 13 / 15 / 20 / 28.

## Motion

160 ms, ease-out, opacity and a 4 px rise ("glaze"). No bounce, no zoom.
Everything respects reduced motion (`appearance.reduced_motion` in
system.toml, `SIMURVAN_REDUCED_MOTION=1`; ADR 0135).

## Rules for components

- Use tokens only; no raw colors in QML.
- Every interactive element has a visible keyboard focus state.
- Every interactive element has an accessible role and name; one with no
  words of its own takes a `label` (ADR 0135). State is never colour alone.
- Opaque pixels only in overlays (lesson learned on Hyprland: straight-alpha
  white can render black).
