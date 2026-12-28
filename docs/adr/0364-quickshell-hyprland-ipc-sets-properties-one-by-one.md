# ADR 0364: Quickshell's Hyprland IPC sets a toplevel's and a monitor's properties one by one

- Status: proposed (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0015 (Simurvan's build of Quickshell), ADR 0327 (Simurvan's first Quickshell patch)
- Changes files: `packaging/quickshell/PKGBUILD` (pkgrel 1.4, a second patch), `packaging/quickshell/hyprland-ipc-no-update-groups.patch`, test `tests/quickshell_hyprland_ipc_test.sh` (CI, shell job), `tests/quickshell_side_by_side_test.sh` (pkgrel 1.4)

## Context

With a QML binding on `Hyprland.toplevels` changing, Quickshell 0.3.2
aborts with "pure virtual method called" (or a segfault) below
`HyprlandToplevel::updateFromObject` or `HyprlandMonitor::updateFromObject`.
Upstream Quickshell issues quickshell-mirror/quickshell#1110 ("Crash on
hyprland endPropertyUpdateGroup after j/clients") and #1145 ("SIGSEGV in
HyprlandToplevel::updateFromObject at startup when a bar widget binds
Hyprland.toplevels") are open; no fix is in a release (0.3.2 is the latest).
Simurvan's bar binds Hyprland toplevels (`shell/bar/Bar.qml`, the workspace
cells' `ws.toplevels`), and so do Motion and Projects.

The cause: inside `Qt::beginPropertyUpdateGroup()` …
`Qt::endPropertyUpdateGroup()`, Qt keeps a pointer to each changed
property's first observer and calls it at the group's end. If handling one
property of the group replaces a QML binding on another, that observer is
destroyed first and Qt calls freed memory. The defect is in Qt (6.12.1 and
its dev branch); outside a group, Qt handles observers that go away during a
notification.

## Decision

1. Simurvan's Quickshell carries a second patch,
   `hyprland-ipc-no-update-groups.patch` (a fix for upstream issues #1110 and
   #1145, by Rico Christensen, 2026-12-24, applied to v0.3.2 unchanged): the
   Hyprland IPC toplevel (`updateInitial`, `updateFromObject`) and monitor
   (`updateFromObject`, `setActiveWorkspace`) set their properties one by one,
   as the IPC event handlers already do. Nothing else changes; the monitor's
   `updateInitial` and the workspace's updates keep their groups (not in the
   reported frames).
2. It is applied in `prepare()` after `side-by-side.patch`, with
   `--fuzz=0`, so a moved line stops the build instead of landing elsewhere.
   pkgrel 1.3 → 1.4 (another build of 0.3.2; Packages never republishes a
   version with other contents).
3. Test `tests/quickshell_hyprland_ipc_test.sh` (CI, shell job): the patch is
   the one the PKGBUILD carries (sources, sum, `prepare()`, pkgrel), touches the
   two files only and only takes the four groups out; on the tag the package
   builds (v0.3.2, 4f508be, cloned; QUICKSHELL_SRC for a local checkout) the
   four functions update in groups, every patch `prepare()` applies goes in
   with no fuzz, and afterwards none of the four has a group left. Under CI a
   tag that cannot be fetched fails the test; offline, that half is skipped
   and said.
4. Drop the patch when a Quickshell release fixes #1110/#1145 (its `prepare()`
   then fails with no fuzz, which says so).

## Consequences

- A binding on `Hyprland.toplevels` that changes while an IPC reply is
  applied no longer takes the shell down.
- A QML observer may now see a toplevel or monitor half updated (one
  property changed before the next), each change notified on its own; the
  IPC event handlers already worked this way.
- A real reproduction (Quickshell under a fake Hyprland socket, a QML that
  rebinds toplevels) is not in CI: the crash depends on Qt's order of
  observers and the test would need Quickshell built twice. The test proves
  the patch reaches the built source instead.
