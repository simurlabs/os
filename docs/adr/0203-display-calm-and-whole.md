# ADR 0203: Display, calm and whole

- Status: proposed (2026-12-16)
- Builds on: ADR 0189 (Monitors panel), ADR 0192 (one Display panel), ADR 0200 (how panels answer a person), ADR 0202 (panels framed like windows)

## Context

The Display panel held brightness and night light over a whole second page
(the old Monitors page) with its own header, a list of every size, a row of
rate buttons, scale chips and an Apply button. It read as two panels and
did not follow ADR 0200. Rotation was missing, and a rule the panel wrote
without `transform` turned a rotated screen back to normal.

## Decision

One page, `shell/panels/pages/DisplayPage.qml`; `MonitorPage.qml` is gone.

1. The answer first: the chosen screen's size as the one large line, and
   under it the screen, rate, scale and rotation.
2. The screens side by side only when there are two or more; Left and
   Right choose one.
3. Brightness (floor 5 percent) and night light, then four rows that step
   with Left and Right: Resolution, Refresh rate, Scale (with the space it
   leaves) and Rotation (Normal, Turned right, Upside down, Turned left).
   Small arrows show on the chosen row and dim at either end. A changed
   value is drawn in the accent.
4. A tries the change for 15 seconds (`simurvan monitors try`); Enter keeps
   it, Esc puts it back, and the summary says which. Backspace undoes a
   choice before it is tried. The keys at the foot follow the chosen row.
5. `simurvan monitors try` takes `--transform 0..7` (the screen's own when
   left out). Every rule the panel writes keeps the screen's rotation
   (`monitor_panel::turned`), as `machine::eval_rule` already does.
6. Rows use `components/PanelRow.qml`, which gains `steps`, `atStart`,
   `atEnd` and `stepped(by)`. Colours come only from Theme.

## Consequences

- Arranging screens, mirroring, variable refresh and a night light
  schedule are not here yet; they need backend work of their own.
- Tests: `tests/shell_display_test.sh` (fails before), five checks in
  `tests/shell_hci_test.sh`, `a_turned_screen_stays_turned_and_normal_adds_nothing`.
