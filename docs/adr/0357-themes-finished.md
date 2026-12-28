# ADR 0357: themes finished — the lock screen's still, films that travel, gapless by proof, stopped when locked

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0080 (the theme is applied again at each login), ADR 0243 (the lock screen's guard), ADR 0250 (the lock screen is one field), ADR 0332 (the shell left alone starts no program), ADR 0354 (theme.json v1, install), ADR 0355 (moving backgrounds, the still cache, films)
- Numbering: ADR 0356 stays reserved for plugins (ADR 0355), so this is 0357.
- Changes: `crates/simurvan-cli/src/theme_still.rs` (new), `crates/simurvan-cli/src/theme_films.rs` (new), `crates/simurvan-cli/src/main.rs` (`theme still`, `theme apply` and `theme render` name the still, `theme check` checks films, `theme new --from` copies films), `crates/simurvan-theme/src/install.rs` (films: allow-list, body check, cap, streamed copy, `film_files`, `copy_file`), `crates/simurvan-theme/src/render.rs` (`for_person_with_still`), `system/usr/share/simurvan/bin/lock` (`lock-state`, the still before each lock), `system/usr/share/simurvan/bin/session` (`lock-state` open before the shell), `crates/simurvan-cli/Cargo.toml` (`libc`), `shell/services/{Motion.qml,MotionLogic.js}` (locked), `packaging/simurvan/PKGBUILD` (optdepends ffmpeg), `crates/simurvan-theme/tests/films_install.rs` (new), `crates/simurvan-cli/tests/cli.rs`, `tests/theme_finish_test.sh` (new), `tests/theme_login_test.sh`, `.github/workflows/ci.yml`, `docs/THEMES.md`, `docs/CLI.md`

## Context

ADR 0355 left four ends open: the lock screen did not show a moving
theme's frame (the shell cached it, nobody read it); `theme install` and
`theme new --from` dropped a theme's films; nothing proved a film gapless
(alpha 3 plan 5.2); and a locked session only covered the wallpaper,
which kept deciding to move under the lock surface. Saman asked for these
finished at the root, "very principled and stable".

## Decision

1. **One stable still, made by the program, not the shell.**
   `simurvan theme still` writes the worn theme's still to
   `$XDG_STATE_HOME/simurvan/still.png`, always a whole PNG, through a
   temporary file and a rename. What it holds, first that can be had:
   (1) for a theme drawn by a shader, the shell's own frame at
   `still_at` from `~/.cache/simurvan/still/<theme>-<W>x<H>.png`, the
   largest size there (the lock screen draws one picture on every
   screen, scaled to fill), read whole and the size its name says, so a
   frame the shell is still writing, or one cut short, is passed over;
   links are never read; a theme no longer drawn by a shader never shows
   an old frame; (2) the theme's picture (a film's poster), decoded and
   written again as PNG (fast compression: at most once per theme change,
   on the way to the desktop at login); (3) the base colour as a 16 px
   PNG the lock screen fills the screen with. `still.json` beside it is
   the stamp of the cheap look (the source by name and time); while it
   holds, nothing is decoded or written, so asking costs a directory
   listing and a PNG header.
   Review round on #416: a frame or picture is read **once**, through a
   handle that follows no link, and the still is made from those very
   bytes (the shell rewrites its cache in place); the stamp keeps both the
   cheap look and the file the still was made from, so a smaller frame
   used in place of a cut one is still followed, and a cut one is not read
   again at every lock.
2. **Who makes it.** `theme apply` (each login, each theme change, ADR
   0080) before it writes the lock screen's theme file; the lock's guard
   before each lock (`simurvan theme still --quiet`, bounded by
   `SIMURVAN_LOCK_STILL_WAIT`, 1 s, then KILL half a second after), so a frame the shell drew after the
   theme was applied is the one shown; and by hand. A slow or missing
   `simurvan` never holds the lock up or fails it.
3. **hyprlock names the stable path.** `$simurvan_wallpaper` in
   `simurvan-hyprlock-theme.conf` is this person's `still.png` (when the
   path can be written into the config as it is, else the picture, as
   before). `theme render hyprlock` says the same text as `theme apply`
   writes, for the person running it. The still is named only while it
   is there (a PNG header at that path); when it cannot be made, `theme
   apply` throws away an old one and the lock screen shows the picture,
   as before (review on #416). The person's own `hyprlock.conf`
   is untouched; it already draws `$simurvan_wallpaper` blurred over the
   base colour.
4. **Films travel with a theme.** `install` allows `intro.*`, `loop.*`,
   `backgrounds/intros/<stem>.*`, `backgrounds/loops/<stem>.*` (stems in
   lowercase letters, digits and dashes) and any film the manifest names
   (`background.kind: "video"`, so its references keep working), with the
   same rules as every file (no link, no path out of the folder, nothing
   executable, opened without following a link and checked through the
   handle), an ending from `.mp4`, `.webm`, `.mkv`, a body that is the
   container its ending says (an MP4 `ftyp` box, EBML for WebM and
   Matroska), and at most 128 MiB each (found films only with a lowercase
   ending, the way the wallpaper layer finds them, so a film carried is a
   film played), refused in MiB with the file's
   name. The copy is streamed and bounded while it is read. `theme new
   --from` copies exactly the films `install` would (`film_files`,
   `copy_file`). `--from-seed` and `--from-image` grow a theme from no
   folder, so there is nothing to carry.
5. **Gapless by proof.** `simurvan theme check` checks every film a theme
   would play (its own and each picture's) with ffprobe and ffmpeg: a
   video stream, no audio stream, video and container timestamps from 0
   (within 1 ms); the intro's last frame against the loop's first, the
   loop's last against its first; every poster (each picture that
   plays that film, chosen by `Plan::films_for`, the one Rust copy of the
   shell's `MotionLogic.films()`: a picture's own film, else the theme's,
   so the theme's film meets every picture without its own and never one
   with its own; Greptile on #416) against the loop's first frame; an
   intro with no loop
   is decoded too. Frames are scaled to 64×36
   by one filter and compared as the mean difference per channel: a
   handoff passes within 3.0, or within twice the film's step before its
   last frame, with that last frame no larger a step itself, so motion
   carried through the handoff passes and a jump or a black frame,
   even on the last frame, fails (review on #416); the poster within 6.0 (a JPEG's loss). Without ffmpeg or
   ffprobe the check says `films: skipped: ffmpeg not installed`, never
   ok: the theme's line is then `colours ok`, never `ok`. Each run is
   bounded (60 s); a film's end is read as a stream holding only its last
   two frames, from its last three seconds (from its start when shorter
   than four). The package lists ffmpeg as an
   optional dependency; the base set already brings it with
   `qt6-multimedia-ffmpeg` (ADR 0355).
6. **Stopped when locked, by a signal, not by being covered.** The lock's
   guard is the one way a lock screen starts (the Lock key, the Power
   panel, Sleep, hypridle's `lock_cmd`, `loginctl lock-session` through
   hypridle). It writes `locked` to `$XDG_RUNTIME_DIR/simurvan/lock-state`
   when it starts and `open` when it ends (an EXIT trap set before it says
   `locked`, which bash runs on HUP, INT and TERM too), each time by a rename. Motion.qml reads it
   through a `FileView` watch (no process, no clock, ADR 0332) into
   `locked_or_idle`, the most binding rule of `motion::decide`: stopped.
   Missing or anything but `locked` is open. The session writes `open`
   before the shell starts (a `FileView` does not watch a file missing at
   its start; review on #416), unless a guard of this person runs, and so
   also clears a `locked` left by a killed guard. A guard holds
   `lock-state.lock` shared for its life; the session takes it alone
   (`flock -n -x`) for its write, never the guard's own lock, which a lock
   asked for meanwhile would take for a running guard (CodeRabbit on
   #416). A guard starting during that write waits for it, so its
   `locked` lands after. logind's `LockedHint` was not
   used: nothing in the shell reads D-Bus for logind, and reading it
   would mean a new process or a new D-Bus client for one bit the guard
   already knows.

## Consequences

- Night, Porcelain and Lapis lock behind their own frame; a theme with a
  picture behind its picture; every other theme behind its colour, as a
  real file, never a missing path.
- `theme render hyprlock` depends on who runs it (their state folder), as
  it already depended on their Reduce motion; `tests/theme_login_test.sh`
  renders for the person whose home it checks.
- A theme made for sharing can carry its films; a film that is not one,
  too large, or linked is refused before anything is kept.
- A film author gets a precise reason when a loop jumps, an intro does not
  meet its loop, a film has sound, or the poster is another frame.

## Not done here

- **The login screen.** The greeter runs as the user `greeter`, which
  cannot read a person's home, and its look (ADR 0072: the Simurgh alone
  on Zafaran night, nothing else) is Saman's. Showing a person's still
  there needs a root-owned spool with a checked copy (as ADR 0133 does for
  the cover, the other way) and his call on the look; proposed, not
  built.
- The shell still writes its cached frame in place (QML has no rename);
  the reader's whole-file check (1) is what keeps a half frame off the
  lock screen.
- A guard killed with SIGKILL leaves `locked` until a new guarded lock
  ends or the session starts again; unlocking a lock screen that outlived
  its guard does not clear it. The same holds on purpose when the lock
  screen keeps failing while Hyprland holds the session locked. The
  wallpaper then stays still, never moves under a lock.
- The frame-by-frame E2E of plan 5.3 (no black or jumped frame on screen)
  needs a GPU session; this proves the files, not the playback.
- GPU, decode and still-making times were not measured on hardware (the
  still for a 3840×2160 picture took 1.7 s in a debug build here).
