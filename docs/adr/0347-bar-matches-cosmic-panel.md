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
- The sound and Bluetooth cells draw COSMIC's icons from their path data, unchanged, filled with the cell's ink (`CosmicGlyph`). Parts COSMIC draws at 35 % stay at 35 %. The older `SoundIcon` and `BluetoothIcon` stay for the OSD and the panels.
- Attribution: "Cosmic Icons" by System76, CC-BY-SA-4.0, in `shell/components/icons/LICENSE-cosmic-icons` and the head of `CosmicIcons.js`; those two files are shared under CC-BY-SA-4.0.

## Consequences
- The bar's icons say less than before: Bluetooth no longer shows connected or searching on the bar (the label and the panel still do).
- `tests/shell_bar_match_test.sh` keeps the numbers and the icons; ADR 0239's test now asks for 32.

## A connected device (Saman, 2026-12-28)

The reference panel shows Bluetooth as on or off only, so a connected
device was not visible on the bar. A device connected now adds a small dot
in the accent colour under the icon: 4 px at scale 1 (a quarter of the
icon), 2 px below it, inside the bar's 8 px padding. It is its own item and
never drawn into the glyph, so the icon keeps the source's shape and
sharpness.
