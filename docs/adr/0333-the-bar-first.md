# ADR 0333: The bar first

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0074 (the desktop's cover), ADR 0245 and 0265 (the menu's speed, a step that warns on a pull request), ADR 0266 and 0313 (every surface opens within its budget)
- Changes: `shell/shell.qml`, `shell/services/Ui.qml` (`restMade`, `coverUp`), `shell/greeter/HandoffCover.qml`, `shell/bar/Bar.qml` (a `PerfProbe`), `tests/bar_start_test.sh` (new), `.github/workflows/ci.yml`

## Context

Alpha 3, item 7.2: a cold bar-start budget. After the login the bar is
the first thing the person sees of the desktop; it should come the same
way every time, at once and whole.

Measured first, on main 3159a074, the real shell in headless sway
(pixman), started eight times, from the shell's start to the bar's first
frame on the screen: 1396 and 1245 ms on the first start (its files read
from the disk), then 815 to 973 ms, median about 900 ms, over two series.
An empty shell with one bar window draws in about 120 ms; taking the
panels, the menu, the two rooms, the OSD, the notification cards and the
drive and password asks out brought it to about 500 ms. The shell made
every surface of the desktop before the bar's first frame, though none of
them but the wallpaper, the bar and the rail is on the screen at the
start; and it started its unseen services (the menu's apps, the Wi-Fi
traffic, the Bluetooth agent, the drives, the sign-in watch, the
clipboard) in the same go.

## Decision

1. **The bar first.** The wallpaper, the island and the rail are made
   from the start, as before. The surfaces that are not on the screen at
   the start (the panels, the menu, the Themes and Fingerprint rooms, the
   OSD, the notification cards, the drive and password asks) are made
   once the island and the rail have drawn their first frame on every
   screen (`Ui.barDrawn`, from the steps the cover already counts),
   on the next turn of the event loop, so never before that frame.
2. **Never in the cover's cross-fade.** In a session greetd started, the
   rest waits for the desktop's cover to go as well (`Ui.coverUp`, set by
   the cover), so nothing it costs falls in the 250 ms reveal.
3. **Made once and kept.** `Ui.restMade` is latched: the surfaces are made
   once, as before, so every open is as fast as it was (ADR 0266, 0313).
   Should the bar never say it drew (the test switch that draws nothing,
   a compositor that never swaps), they are made after 3 s with no cover
   up all the same. A key, an IPC call or a notification in between is
   held by its service and shown once its surface is made.
4. **The unseen services start with the rest.** The shell's own start
   touches only what the bar draws and the notification server (Theme,
   Status, Layers, Notifications); the menu's apps, "100% once", the
   Wi-Fi traffic, the Bluetooth agent, the drives, the sign-in watch and
   the clipboard start with the rest, a fraction of a second later. The
   polkit agent still registers from the start.
5. **Held by a test, both ways.** `tests/bar_start_test.sh` reads the
   sources, and live starts the real shell eight times: on every start the
   rest must be made after the bar's first frame (an order, so it fails a
   pull request too); then, over the starts after the first, the median
   within 1500 ms and the slowest within 2500 ms on the runner, so a start
   is never fast one time and slow the next. The time runs in the speed
   step beside the menu's, under its gate: it only warns on a pull request
   (ADR 0265), and stays the one step allowed to.

## Results

The same harness and machine, eight starts each, two series:

| | first start | the starts after it | median |
|---|---|---|---|
| main 3159a074 | 1396, 1245 ms | 815 to 973 ms | about 900 ms |
| this change | 1026, 1056 ms | 573 to 764 ms | about 595 ms |

About a third less to the bar's first frame, and a narrower spread. The
rest is made about 100 ms after the bar's first frame.

## Consequences

- The menu, a panel or a room asked for in the first fraction of a second
  opens once it is made, a moment later than it would have.
- Not measured on real hardware or with a GPU; the numbers are a headless
  compositor's, and the budget is held on the CI runner.
