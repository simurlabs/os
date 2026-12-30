# ADR 0377: Five looks for the bar: Strip, Float, Island, Capsule and Bare

- Status: proposed (2026-12-30; item 9 of Saman's list, "many varied, beautiful bars, a Bar section in the menu to choose"; he picked these five from six drawn, asked Float, Island and Capsule to be "naturally and pleasantly curved at their ends", and every workspace a number)
- Date: 2026-12-30
- Builds on: ADR 0028 (layered settings), ADR 0187 (the bar), ADR 0191 and 0282 (any edge, cells in three zones, dragged), ADR 0239 (the Simurgh), ADR 0256 (cells answer at almost no cost), ADR 0340 (the Bar page), ADR 0347 (the bar's sizes), ADR 0353 (the clock on the middle), ADR 0367 (one light), ADR 0371 (Glass and Rounded corners)
- Changes: `shell/services/BarOrder.js` (`styles`, `style`, `inset`, `curve`, `packed`, `pieces`, `span`), `shell/services/Ui.qml` (`barStyle`, `setBarStyle`, `barInset`, `barReach`), `shell/bar/Bar.qml`, `shell/components/BarCell.qml`, `shell/bar/BluetoothCell.qml`, `shell/bar/Osd.qml`, `shell/bar/DriveAsk.qml`, `shell/components/Icon.qml`, `WifiIcon.qml`, `BatteryIcon.qml`, `SoundIcon.qml`, `BluetoothIcon.qml`, `SimurghMark.qml` (`shade`), `shell/components/Icons.js` (`bar-style`, our own), `shell/launcher/bar/BarView.qml`, `shell/services/Menu.qml`, `system/usr/share/simurvan/actions.json`, `shell/settings/bar.json`, `tests/shell_bar_styles_test.sh` (new), `tests/shell_bar_test.sh`, `tests/shell_logic_test.sh`, `.github/workflows/ci.yml`

## Context

The bar had one look: a square strip along an edge (ADR 0187). People
choose a desktop partly by how its bar looks, and the strip suits some and
not others. Saman asked for several looks, each beautiful, chosen in one
place; he picked five from six drawn (a thin text line and two corner tabs
were dropped).

What shaped it:

- Every look must keep everything the bar does: the cells, their order and
  dragging, every edge, bar mode (SUPER+X), the panels opening over their
  cell, Glass and the Shelf. One bar with a look, not five bars.
- The bar's cells answer at almost no cost on any machine, software
  rendering included (ADR 0256): no layer, shader or effect in the bar. So
  no drop shadow under a floating bar, and no blurred shade behind text.
- A bar with no strip must still read on a bright wallpaper.

## Decision

1. **Five looks**, kept as `style` in the bar section (ADR 0028; the
   system layer ships `strip`, an unknown value reads as Strip), chosen on
   the menu's Bar page, by the menu's rows ("Float bar") or by a middle click on the bar's empty part (the next look, round; a cell keeps its own middle click):
   - **Strip**: as before, the whole edge, square, with its hairline.
   - **Float**: the same strip 8 px off the edge and the screen's corners,
     its ends curved, a 1 px border so it holds its shape on any wallpaper.
   - **Island**: three pieces, the start, the centre and the end, each as
     long as its cells, the wallpaper between them.
   - **Capsule**: one piece in the middle, half-circle ends, as long as all
     the cells packed end to end (the clock is then not on the exact middle;
     the whole capsule is).
   - **Bare**: no strip at all, the cells on the wallpaper.
2. **The curve** is two fifths of the bar's thickness (13 px on the 32 px
   bar), so it looks the same at any height; Capsule's is half. These are
   the looks' own shape and do not wait for Rounded corners (ADR 0371),
   which keeps deciding the rest of the shell; Strip stays square.
3. **Off the edge.** The bar's window holds the 8 px and keeps windows
   clear of it (its exclusive zone is the thickness plus the inset); what
   stands by the bar (the on-screen display, the drive card) keeps clear of
   `Ui.barReach`. Dragging the bar to another edge works from any look.
4. **Island and Capsule** draw their pieces behind the cells from the same
   layout that places the cells (`BarOrder.pieces`, `BarOrder.span`,
   `BarOrder.packed`), so a piece always ends where its cells end, while a
   cell is dragged too; a zone with nothing shown has no piece.
5. **Bare reads on any wallpaper** without an effect: every text in a cell
   is raised (`Text.Raised`) on a shade, and every icon draws its shape
   again one pixel lower in that shade, under itself (`shade`, made only
   when asked for, so the rest of the shell pays nothing). The shade is
   black at 70 % on a dark theme, white at 75 % on a light one.
6. **The Bar page** shows the five as small pictures of a screen with the
   bar on its foot, under the edge picture. Tab reaches them; Left and
   Right (or H and L, Home, End, 1 to 5) choose at once, a click too; one
   light, the keys' or the pointer's (ADR 0367); the chosen one has the
   accent's border and its name in the accent. Up and Down move between the
   pictures, the edges and the clock's switches.
7. Workspaces stay numbers in every look; on Bare the cells rest in the
   full text colour (not the softer one), so they read on the wallpaper.
8. **Blur follows Glass, and Glass alone** (Saman, 2026-12-30: "only blur
   when Glass is on in the system; that is logical"). With Glass on, every
   look with a surface is frosted (Strip's and Float's strip, Island's and
   Capsule's pieces); there is no blur switch of the bar's own.

## Consequences

- One look is a setting, not a theme: any theme wears any look, Glass
  frosts whatever surface a look has (Island's and Capsule's pieces too),
  and Bare has none to frost.
- Float, Island and Capsule take 8 px more of the screen's edge than Strip.
- No shadow under a floating piece (ADR 0256); the border gives it its
  shape. Bare's shade is a crisp one-pixel shade, not a soft glow.
- On a side edge the pieces run down the side the same way.

## Not done

- A look per screen, and per-look heights: one look for every screen, the
  bar section's height for all.
- Tray icons in Bare carry the app's own picture and get no shade.
