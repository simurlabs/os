# ADR 0337: The screen is its own menu

- Status: proposed (2026-12-27)
- Date: 2026-12-27
- Builds on: ADR 0254 (the layout drawn to scale), ADR 0287 (the Display panel, minimal), ADR 0317 (an external screen's own brightness)
- Revisits: ADR 0254 (every change tried for 15 s, then kept or put back), ADR 0275 (no resolution or refresh choice), ADR 0287 (the map only with two or more screens; variable refresh as a row)
- Changes: `crates/simurvan-cli/src/monitor_panel.rs` (`HAND_STEPS`, `MIN_LOGICAL`, `scales_for`, `set_layout`, `commit`, `save_block`, `with_block`), `crates/simurvan-cli/src/main.rs` (`monitors set`), `docs/CLI.md`, `shell/components/Icons.js` (`minus`), `shell/panels/pages/DisplayPage.qml` (no trial; `StepRow`; the card, `cardOpen`, `openCard`, `closeCard`, `setSize`, `setRate`, `answerAsk`, `sizes`), `shell/services/Display.js` (`sizeName`, `sizesOf`, `ratesOf`, `rateKey`, `rateLabel`, `modeFor`, `cardLine`), `shell/services/Ui.qml` (`askScreen`, `openScreen`), `shell/bar/Wallpaper.qml` (a right click), `tests/shell_display_test.sh`, `tests/shell_logic_test.sh`

## Context

The Display panel listed every setting of the chosen screen under the
map: on or off, brightness, main screen, a copy, text size, rotation,
variable refresh. With two screens the panel was long before anyone
asked for any of it, and a person who wanted a lower resolution for a
game or a projector had no way to choose one (ADR 0275 took the choice
away). People reach for a screen's settings from the screen itself: a
right click on it.

## Decision

1. **Closed, the panel is the screens and the light.** The map, the
   brightness and night light. The map now shows with one screen too,
   since its tile is where the screen's settings open; arranging still
   needs two.
2. **A screen's card.** A right click on a tile, a click on the tile
   already chosen, or Menu or Shift+F10 on the map opens that screen's
   card under the map, its notch pointing at the tile. It names the
   screen and says what it will be ("1440p · 120 Hz · 27 in"), then its
   settings in this order: Resolution, Refresh rate, Scale,
   Rotation, then (with two or more screens) Use this screen, its own
   Brightness, Shows. Esc, its x, or another click on the
   tile closes it. It takes the keyboard on its first row when it opens.
   By keyboard: Enter, Menu or Shift+F10 on the
   map opens it; Down and Tab walk its rows, Left and Right (or - and +
   on Scale) pick, Esc closes it and gives the keys back to the map.
3. **A right click on a screen's empty desktop opens that screen's card.**
   Only the right button; every other click on the desktop stays the
   compositor's.
4. **Sizes by the names people use, and only the ones worth having.**
   4K, 5K, else the height and p (1440p, 1080p). The native size and the
   smaller ones of its shape (within 2 %), largest first, each name
   once, at most four; every shape when the native size is unknown.
   A size goes to its fastest rate and keeps its text size when that
   size shows it sharp, else the sharp one nearest it.
5. **Rates as whole Hz, at most three, fastest first;** 59.95 and 60 are
   one rate and the faster is kept.
6. **No variable refresh choice.** It is a detail most people never
   touch; a change keeps the screen's own setting.
7. **Every choice on one line.** A chip is as wide as its word; when the
   words do not fit, the chips share the line and a long word is cut
   short. Rotation reads Normal, Right, Flipped, Left.
8. **The main screen is chosen on the map.** Every screen's tile carries
   a round home mark at its top right corner, filled on the main one; a
   click on another's mark (or M on the map) makes it main at once. The
   Main screen row is gone.
9. **Set at once, no trial.** Every choice (a chip, a step, a drag, the
   main mark) is set the moment it is made and kept by a new command,
   `simurvan monitors set --layout`: it puts back a trial still running,
   plans against the screens as they are, changes them, then writes the
   panel's block; when the block cannot be written it puts the screens
   back, so what shows is always what is saved. No trial file, no
   revert waiting, nothing another caller's trial can be confused with.
   No countdown, no Keep or Put back, no Try strip, no A, Backspace or
   revert keys. The page takes no other change until the screens are
   read back, so the next change is made against what shows; a change
   that fails is said and the page shows the screens as they are. An off
   screen or a copy, which has no tile, opens its card from its chip.
10. **Scale, in ×, up to 4, as a stepper.** Less, the value, more, on one
   line, through the sharp whole and quarter steps (`HAND_STEPS` adds
   2.75 and 3.25 to 4 by hand; detection keeps its own list). A screen's
   short side keeps at least 540 logical pixels (`MIN_LOGICAL`, was
   720): 4K goes to 4, 1440p to 8/3, 1080p to 2.
11. **Text size in pixels is not a screen's.** A font size is one for
   the whole desktop (fonts are not drawn per screen), so it belongs in
   Appearance with the font chooser, not in a screen's card.
12. **A trial changes one step at a time.** Starting a trial, its timed
   revert, `keep` and `set` each hold one lock (`monitor-trial.lock` in
   the runtime folder) from reading the trial's record to their end. A
   revert whose time comes during a keep waits, then finds the trial
   kept, or still there when the keep failed, and puts it back; a set
   waits for a revert under way, so an old put back never lands after a
   new layout. The kernel lets the lock go when its holder ends, however
   it ends.

## Consequences

- The panel opens short; settings appear only for the screen asked for.
- A person can pick 1080p for a projector or a game, and back.
- Variable refresh is set only from the configuration now.
- With no trial, a mode a screen lists but cannot show stays until it is
  changed back from another screen or the configuration; modes come from
  the screen's own list, so this is rare.

## Not checked

- On Hyprland itself: renders come from the sway harness with a fake
  `simurvan monitors list`; a real mode switch, and a right click on a
  real desktop under Hyprland, are unchecked.
