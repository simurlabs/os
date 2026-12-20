# ADR 0247: The bar's type and its popups

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Builds on: ADR 0245 (the Simurvan shell's own look), ADR 0246 (every panel one family), ADR 0187 (the bar)
- Changes: the bar, the on-screen levels (OSD), the notifications that pop up and the tray's menu leave the monospace face and the lines around them; the bar's inner cells take the shell's inner corner. The bar's layout is unchanged here: its redesign waits for Saman's choice of direction.

## Context

After ADR 0245 and 0246 the bar and the small surfaces it raises were the
last parts in the old look: the clock, the workspace numbers, the branch,
every figure in a monospace face (the strongest cue that read as another
project's bar), the OSD and the notifications framed in a line, the
tray's menu framed in the windows' border colour. The brief (2026-12-20)
asks for the bar without the monospace clock look, and for the bar's
layout only after Saman chooses a direction (asked 2026-12-20 04:16).

## Decision

1. **Type.** Every figure in the bar (the clock, the date, the
   workspaces, the branch and its changed files, the focus timer, the
   levels) and in the OSD and the notifications is in Inter with tabular
   figures. Monospace is gone from the shell.
2. **No lines.** The OSD and a notification have no line around them; a
   line of danger appears only when the OSD warns or a notification is
   critical. The tray's menu is the shell's surface (no frame).
3. **Corners.** The bar's inner cells (a workspace, the project mark) use
   `Theme.radiusSmall`; the bar itself stays a square strip.

## Consequences

- The bar keeps its cells and places; only its type and corners change.
- Not checked: a GPU, a real screen, a real session or real hardware.

## Tests

- `tests/menu_perf_test.sh`: no monospace in the bar, its popups or the
  notifications; no line around the OSD and the notifications except
  danger's; the tray's menu is the shell's surface.
- `tests/shell_hci_test.sh`: the tray's menu wears no frame.
