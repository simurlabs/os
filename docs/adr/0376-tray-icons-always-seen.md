# ADR 0376: Tray icons are always seen, never the checkerboard

- Status: proposed (2026-12-30; Saman: Telegram's tray icon was white on the light theme, Elisa's was a magenta and black checkerboard; "fix it for good, for every program")
- Date: 2026-12-30
- Builds on: ADR 0187 (the tray), ADR 0256 (bar cells), ADR 0347 (the bar's sizes)
- Changes: `shell/components/TrayIcon.qml` (new), `shell/components/TrayLook.js` (new), `shell/bar/Tray.qml`, `tests/tray_icons_test.sh` (new), `tests/shell_bar_icons_test.sh`, `.github/workflows/ci.yml`

## Context

The tray drew `SystemTrayItem.icon` as it came. Two ways it failed:

- An app that names an icon the theme does not have (Elisa asks for
  `elisa`; the theme has `org.kde.elisa`) got Quickshell's missing-icon
  checkerboard.
- Many apps send a "panel" icon in one colour, white for a dark bar
  (Telegram). On a light theme it was white on white.

Both are the app's choice, so every app can do it; the fix belongs in the
shell, once, not per app.

## Decision

1. **A source that is always drawn** (`TrayLook.pick`): the app's own
   when the theme has the name, or it is a picture the app sent, or it
   lives in the app's own icon folder (`?path=`, which only Quickshell can
   search); else the icon of the app's desktop entry, found by the item's
   id, the icon name, then its title; else the theme's icon for any
   program. Never a source that draws the checkerboard.
2. **A one-colour icon wears the text colour** (`TrayLook.oneColour`):
   one canvas per icon reads its pixels once per source and, for an icon
   whose opaque pixels are grey and of one tone, paints its shape in
   `Theme.text` (`source-in`), again when the theme changes. A canvas
   draws on every renderer, the software one included (VMware, after a
   watchdog restart), where a shader effect draws nothing; its backing
   store is the window's own pixels, so the shape is crisp at 125 %, and
   its pixels are read whole at that size (the window's pixel ratio
   times the canvas), never only its top-left part. A coloured icon (a logo, a red alert, a grey icon with
   a small coloured badge) and a black-and-white drawing keep their
   colours. The canvas lets go of the picture it read before, so an icon
   that changes often (a counter) holds nothing back.
3. **The desktop entry is looked up again** once Quickshell has scanned
   the entries, so an icon that appears at the shell's start finds it.
4. **A checkerboard is caught by its pixels.** A name in the app's own
   folder can still be missing, and Quickshell's provider then draws its
   checkerboard as a picture that loads like any other; the canvas that
   reads the icon knows it (magenta and black squares) and the icon falls
   to the desktop entry's, else any program's. The shape is painted kept
   to the picture's proportions, centred, as the icon itself is drawn, and
   what was drawn for the icon before is cleared as soon as it changes.

## Consequences

- Every tray app is seen on every theme; a new theme needs nothing.
- Nothing per frame: one small canvas painted when an icon or the theme changes.
- `tests/tray_icons_test.sh` runs both functions with node (the
  fallbacks, white and black panel icons, a coloured logo, a red alert, a
  black-and-white drawing, a small badge) and checks the tray uses them;
  `tests/tray_icons_drawn_test.sh` runs the real `TrayIcon` under Qt on
  the software renderer and the default one, at 100 % and 200 %, grabs the frame and checks
  the white icon drawn in the text colour, the logo in its own, a wide
  icon kept to its shape, a drawn checkerboard replaced, and a missing
  name falling to its entry once the entries are scanned.
