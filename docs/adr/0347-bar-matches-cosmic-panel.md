# ADR 0347: The bar matches COSMIC's top panel (size XS)

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0187 (bar cells), ADR 0239 (34 px bar), ADR 0256 (CellFace), ADR 0269 (sound icon), ADR 0272 (Bluetooth icon)
- Changes: `shell/settings/bar.json` (height 32), every `Layers.bar.height ||` fallback, `shell/services/Theme.qml` (`radiusApplet`), `shell/components/CellFace.qml` (capsule wash), `shell/components/CosmicGlyph.qml` (new), `shell/components/icons/CosmicIcons.js` and `LICENSE-cosmic-icons` (new), `shell/bar/Bar.qml` (sound cell), `shell/bar/BluetoothCell.qml`, tests

## Context
Saman asked for the bar to match COSMIC's default top panel: its height, icon size, spacing, hover and the sound and Bluetooth icons.

COSMIC's default panel (cosmic-panel `data/default_schema/com.system76.CosmicPanel.Panel/v1`, `cosmic-panel-config/src/panel_config.rs`) is size XS, spacing 0, margin 0, padding 0 for a panel that is not the dock (`padding_with_theme`, `cosmic-panel-bin/src/space/panel_space.rs`). At XS a symbolic applet icon is 16 px with applet padding 8 across the bar and a shrinkable padding of 12 along it (libcosmic `src/applet/mod.rs`, `suggested_padding`): an icon button is 40 x 32, and the panel is 16 + 2 x 8 = 32 px thick (`layout.rs`). The button class `AppletIcon` keeps the default corner `radius_xl` (160 in the Round theme: a capsule). The audio applet shows `audio-volume-{muted,low,medium,high,overamplified}-symbolic` at 0 / under 33 / under 66 / to 100 / above 100 %; the Bluetooth applet shows an active or a disabled icon, the same shapes as Cosmic Icons' `bluetooth-active-symbolic` and `bluetooth-disabled-symbolic`.

## Decision
- The bar is 32 px tall (was 34); icons stay 16 px; a cell keeps 12 px along the bar (40 px for an icon cell, as COSMIC) and cells meet with no spacing.
- The hover and open wash is a capsule: `radius: Math.min(height / 2, Theme.radiusApplet)` with `radiusApplet: 160`. Simurvan's own colours are kept.
- The sound cell draws COSMIC's icons from their path data, unchanged, filled with the cell's ink (`CosmicGlyph`). Parts COSMIC draws at 35 % stay at 35 %. The older `SoundIcon` stays for the OSD and the panels. Bluetooth keeps Simurvan's own rune (see below).
- Attribution: "Cosmic Icons" by System76, CC-BY-SA-4.0, in `shell/components/icons/LICENSE-cosmic-icons` and the head of `CosmicIcons.js`; those two files are shared under CC-BY-SA-4.0.

## Consequences
- `tests/shell_bar_match_test.sh` keeps the numbers and the icons; ADR 0239's test now asks for 32.

## Bluetooth stays Simurvan's own icon, optically matched (Saman, 2026-12-28)

COSMIC's Bluetooth icon is not used: the bar draws Simurvan's own rune
(`BluetoothIcon`, ADR 0272), which already says connected (a dot on each
side), searching (waves), on and off. The separate dot under the icon that
an earlier revision of this record added is gone.

Capped at the wide icons' row (ADR 0284: as tall as the speaker), the thin
rune was 8 x 12 px at the 16 px icon size and read smaller than its
neighbours. Measured at 16 px (ink box at 25 % coverage), the set is:
sound 16 x 12, Wi-Fi 16 x 12, battery 16 x 10, the line icons 11 to 16 wide
and 14 to 16 tall (bell 14 x 16, microphone 12 x 16). A tall, narrow glyph
is now matched by eye instead: fitted, its ink is `Theme.barGlyphTall`
(15/16) of the box tall, about 9 x 16 px for the rune alone and 13 x 16 with
the connected dots, its stroke the line icons' 1.17 px on screen, and its
upright stem on a pixel's middle so it stays crisp. The wide icons keep
filling the box's width. The change is in `BluetoothIcon` (its fitted
scale), not in the bar's layout.
