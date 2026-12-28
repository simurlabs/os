# ADR 0358: the login screen wears the chosen theme's accent

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0072 (the login screen is the Simurgh and one field), ADR 0074 (the held bird and the progress line), ADR 0079 (the cover's pictures), ADR 0082 (the light of the hour), ADR 0133/0159 (the greeter's own directory and its package hook), ADR 0354 (theme.json v1, accent contrast), ADR 0357 (the lock screen's still; open in #416, untouched here)
- Amends: ADR 0072 decision 1 (the Simurgh's palette) and 2 (the field's saffron) on the login screen only; ADR 0082 (no hour light while tinted)
- Changes: `crates/simurvan-theme/src/greeter_accent.rs` (new), `crates/simurvan-theme/src/lib.rs`, `crates/simurvan-cli/src/main.rs` (`theme greeter-accent`, hidden; `theme apply` publishes), `system/usr/share/simurvan/bin/greeter-accent` (new), `system/usr/share/polkit-1/actions/org.simurvan.greeter-accent.policy` (new), `system/usr/lib/tmpfiles.d/simurvan-greeter-accent.conf` (new), `shell/greeter/{AccentRecord.qml,Line.qml}` (new), `shell/greeter/{Zafaran.js,Simurgh.qml,Hairline.qml,Greeter.qml,CoverScene.qml,CoverGrab.qml,CoverFace.qml,HandoffCover.qml,Handoff.js}`, `crates/simurvan-theme/tests/greeter_accent.rs` (new), `tests/greeter_tint_test.sh` (new), `tests/greeter_tint_qml_test.sh` (new), `tests/{greeter_test.sh,shell_logic_test.sh}`, `.github/workflows/ci.yml`, `docs/THEMES.md`

## Context

Saman, 2026-12-28: the Simurgh and the password area on the login screen
take the main (accent) colour of the theme the person chose; everything
else stays as ADR 0072 (the Simurgh alone on the night, minimal). The
background stays the night; the person's wallpaper or still is never shown
on the login screen. And, emphatically: the tinted Simurgh must be top
quality, with no pixelation or jagged edge at any scale; the SVG stays its
only source.

The login screen runs as the user `greeter`, which has no home and cannot
read anyone's (`ProtectHome`-like by ownership, and by design: nothing
private may reach the screen before a login). Its own directory,
`/var/lib/simurvan/greeter`, is writable by `greeter` (its caches and
software verdict, ADR 0076/0159), so it is not where root should leave
something a person's choice set.

## Decision

1. **One tiny, public record.** `/var/lib/simurvan/greeter-accent/accent.json`,
   one fixed line: `{"version":1,"accent":"#RRGGBB","light":"#RRGGBB"}`.
   Nothing else: no name, no path, no picture. 0644 root:root in a
   directory 0755 root:root (tmpfiles.d, and made by the writer when
   missing), apart from the greeter's own directory, never emptied by the
   package hook. Written whole or not at all: a temporary file in the same
   directory (`O_EXCL|O_NOFOLLOW`, 0644, fsync), renamed over the old one,
   the directory fsynced. A directory that is a link, writable by others,
   or not the writer's own is refused; a link in the file's place is
   replaced, never followed. Read back only in exactly its written form
   (≤ 128 bytes, the keys in order, uppercase hex), in Rust and in
   `Zafaran.js` alike.
2. **The contrast guard, in Rust.** `greeter_accent::record`: the accent is
   kept only at ≥ 3:1 on the night `#1A1D24` (WCAG non-text contrast: the
   Simurgh and the line); otherwise the record is saffron `#D9B66C` and
   gilt `#F0D79C`, today's look. The light (a password shown with Tab, the
   held bird) is the accent lifted toward white from 35 % in 5 %
   steps until it reads at ≥ 7:1; saffron's light is gilt itself. Every
   kept accent therefore has a readable light (tested over a grid of
   colours).
3. **The narrow privileged path: pkexec and one polkit action.** Chosen
   over the alternatives:
   - a systemd path unit cannot see a file in a home (and should not);
   - greetd's PAM `pam_exec` (as `login-hold arm` uses) would have root
     read a person's theme at login, from their home, before their session
     exists: more trust in more user data, at the most sensitive moment;
   - a setuid helper is a standing privilege on every call;
   - a socket-activated service is a daemon's worth of surface for two
     colours.
   The repo already relies on polkit (the shell is the polkit agent, ADR
   0323; quickshell depends on polkit; `pkexec simurvan firmware ...`).
   `org.simurvan.greeter-accent` allows only the active local session
   (`allow_active yes`, `allow_inactive no`, `allow_any no`), without a
   password, to run exactly `/usr/share/simurvan/bin/greeter-accent`
   (`org.freedesktop.policykit.exec.path`). That helper takes exactly one
   `#RRGGBB` (bash regex) and execs `simurvan theme greeter-accent -- HEX`,
   which checks it again (`parse_arg`), applies the guard and writes. The
   only input crossing the boundary is a six-digit hex string; root reads
   nothing of the person's.
4. **Who publishes, and when.** `simurvan theme apply` (every theme choice,
   Appearance change, By hour, and every login, ADR 0080) writes the worn,
   dressed theme's accent as the person's wish
   (`$XDG_RUNTIME_DIR/simurvan/greeter-accent.wish`) and, unless the record
   already says it, starts one detached publisher (`simurvan theme
   greeter-accent-publish`, hidden): a theme change or a login is never
   held by it. The publisher takes a lock in the runtime directory (one at
   a time), waits at a login until the desktop's cover has gone
   (`simurvan-handoff-done`, at most 15 s, so the cover drawn wears the
   login screen's tint), then runs `pkexec --disable-internal-agent
   /usr/share/simurvan/bin/greeter-accent HEX` (at most 10 s) and reads the
   wish again: a choice made while a helper was pending is published next,
   so **the last choice always wins** (Lapis then Night ends on Night). It
   stops at the first refusal. No pkexec, no helper (a test, another
   system), or a refusal (ssh, an inactive session): nothing changes,
   silently. **Multi-user: the last person who applied a theme or logged
   in wins**; the record is one machine-wide value, as the login screen is
   one screen.
5. **The login screen reads it once.** `AccentRecord.qml`: a `FileView`
   with `blockLoading` (one line, before the first frame, so the first
   frame is already right and no saffron-to-accent flash), never watched,
   no process, no timer. No record, or one not exactly in its form:
   untinted, which draws exactly as before (the same images, the same
   values; a saffron record reads as untinted too). Never delays or breaks
   a login: a missing or wrong file is the old look.
6. **The Simurgh stays a vector.** Its SVGs (`art/simurgh.svg`, one fill
   `#D9B66C`; `art/gilt.svg`, one fill `#F0D79C`) are read as text only
   when tinted, their one fill replaced by the accent and its light
   (`Zafaran.js recolour`), and handed to the same `Image` as a
   `data:image/svg+xml;base64,` URL: Qt's SVG reader draws the paths at
   `sourceSize` = the item's size × `Screen.devicePixelRatio`, smooth and
   antialiased, exactly as the shipped file is drawn. No raster colourise
   effect (no MultiEffect, ColorOverlay), no PNG of the mark shipped or
   made, no bitmap scaled up; it works with software rendering too. If an
   SVG does not take the fill, the whole screen stays untinted.
7. **What takes the accent.** The Simurgh (and the held bird in the
   accent's light), its halo (a blur, light rather than the mark: the
   shipped halo's alpha painted once in the accent with a `Canvas`,
   source-in, QPainter, software rendering too), the password's dots and
   hairline (`Line.qml`: the picture's fade drawn as a horizontal gradient
   of the accent; the picture itself when untinted), and the password
   shown with Tab (the light). The Caps Lock / layout hint stays gilt: it
   is the boot screen's hint word for word (ADR 0091, drawn by Plymouth
   too, held by tests/boot_screen_test.sh). The ember of a wrong password,
   PAM's parchment words, the night and the layout are unchanged. A tinted bird
   has no hour light (ADR 0082): the hour's colours would fight the
   person's accent. The entrance's gilt trace (ADR 0077) stays the light
   it is.
8. **The handoff stays one picture.** The cover's pictures (ADR 0079) are
   made by the login screen from the same tinted `CoverScene`, and
   `CoverGrab` waits until a tinted halo is painted before grabbing; the
   desktop's drawn cover (no picture) reads the same record through the
   same `AccentRecord.qml`. A tinted halo whose picture cannot load holds
   nothing (there is then no halo on either side). At logout the desktop's
   cover reads the record again (the login screen never does), so a theme
   changed during the session is the colour the cover fades in with and
   the next login screen wears; the login-time pictures, made in the old
   tint, are then not shown and the cover is drawn. A tinted picture's name also
   carries its accent (`Handoff.coverKey(..., tint)`, `-7AA2F7`), so a pair
   an earlier login screen left in `/run/simurvan/cover` in another tint
   (that directory is emptied only when greetd starts) is never taken for
   this one; untinted names are as before. `Handoff.js coverArt`
   now also hashes `Line.qml`.

## Consequences

- The login screen greets each machine in the colour of whoever last chose
  a theme or logged in; with one person, always theirs.
- The boot screen (Plymouth) stays saffron; the step from the boot screen
  to a tinted login screen is a change of colour of the bird only, at the
  login screen's first frame.
- A record is world-readable by design: it says which accent the last
  person wears, nothing more.
- Not done: the boot screen's bird, a per-person record chosen by the
  person picked with Up/Down (the record would have to name people).
