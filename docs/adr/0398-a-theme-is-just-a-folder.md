# 0398. A theme is just a folder: in the switcher the moment it is there

- Status: proposed
- Date: 2026-12-31
- Builds on: ADR 0251 (the Themes room), ADR 0252 (one's own themes), ADR 0283 (a theme is a folder), ADR 0354 (data only), ADR 0381 (theme.toml)

## Context

Saman, 2026-12-31: the strict install annoyed him. A theme maker should
put the theme in their own config, `~/.config/simurvan/themes/<name>/`,
one folder per theme and nothing else, and the theme should be in the
switcher as soon as the folder is, with no command. His test: copy a
folder in with the file manager or `cp -r`, and it is there at once.

What stood in the way:

- The Themes room asked for the list (`theme list --json`) only when it
  opened, so a folder copied in while it was open did not show.
- A folder was refused whole for small things: a file in `wallpapers/`
  not named `<n>-<name>.jpg`, or a `name` in its file other than the
  folder's (so renaming the folder broke the theme).
- `theme install` refused the whole theme for any file that was not a
  theme's: notes, a JPEG preview, a script, a link, a picture marked
  executable by a stick.

## Decision

1. **A theme is any folder.** Any folder in `~/.config/simurvan/themes/`
   whose name a theme may have and which holds a theme file that reads is
   a theme, next to the built-in ones. There is no install step. The
   folder's name is the theme's, whatever `name` its file says, so a
   renamed or copied folder is that theme at once. A folder named
   otherwise (`Forest Night/`) is passed over and named by `theme list`
   so it can be renamed.
2. **Followed, not asked.** `simurvan theme list --json --watch` writes
   the list as one line of JSON, then again each time it changes. It
   follows the themes folder and every folder in it, three deep, with
   inotify (the workspace's `rustix`, as install-core takes it: no new crate),
   sleeping in the kernel between changes. The Themes room runs it with
   the shell and takes each line; it is started again if it stops (2 s,
   doubling to 5 minutes). Opening the room only makes sure it runs.
   The folder that holds the themes folder is watched for the themes
   folder itself, so one removed and made again, or moved away and
   back, is still followed; so is `system.toml` beside it, whose
   `theme.strict` decides which themes are offered. Other settings
   written beside them wake nothing. A theme folder kept elsewhere and
   linked in is followed through its link, as it is read through it
   (three deep, which ends a link that loops). A film a theme names is
   at most that deep (`manifest::FOLDER_DEPTH`, one constant for the
   validator, the stamp and the watches), so editing any film it wears
   renders it again (Greptile on #484).
   The watches are made anew, on an inotify of their own, each time the
   list is read again, so a theme folder unlinked or moved away is no
   longer watched and watches never pile up (Greptile on #484). A theme
   being tried in the Themes room that is removed ends the trying: the
   theme in use is put back, so Enter never keeps another card's theme.
   A watch the kernel refuses for any reason but the folder going (the
   limit of folders one may watch reached) ends the watcher, so the
   shell starts it again later rather than it sleeping on folders it
   does not watch. The watcher also ends with the shell that started it
   (a pidfd of its parent, polled with the inotify): it writes only on a
   change, so a write alone never says the shell left, and one left
   behind slept on the folders for good (CI on #484, where
   `shell_live_test.sh` waited on it under strace).
3. **A copy in progress shows once it reads.** Every change in the
   folder (a file closed after writing, created, moved, removed) makes
   the list again, and a theme is offered only once its theme file
   reads; a half-written `theme.toml` is no theme yet, and the theme
   comes with the change that completes it. Temporary folders (`.name`)
   are never watched or listed.
4. **Read once per change.** The watcher keeps each theme's card with the
   stamp of its folder (every file's and folder's path, size, times of
   change of its data and of itself, and permissions, read through
   links); a theme is read again only when its stamp changed, so copying
   in forty pictures costs no rereading of the others, and a theme made
   readable again by a chmod is read again. Each card carries its stamp
   as a hash, so a change the card does not show (its motion, a picture)
   is still a new list; the Themes room keeps each render with the stamp
   it was made from and drops it when the theme's stamp changes, or when
   the theme changed while it rendered (`shell/services/ThemesLogic.js`).
5. **Install is a plain copy.** `theme install` copies the files a theme
   is made of into the folder and leaves out everything else, saying
   what (a link, a script, notes, a film that is not one, a file over its
   size; the first 64 by name, the rest counted). It never refuses a
   theme for what else its folder holds; a
   folder with more theme files than a theme may hold (64) is refused at
   the first one over, before anything more is read. A
   theme's file with an executable bit is copied without it (0644).
   Still data only: each kept file is read once through a handle that
   follows no link, films are checked for their container, the copy is
   checked again, and nothing in a theme is ever run. The theme is
   named by its folder, as one copied in by hand is (a git repository by
   its own name); a folder named as no theme can be falls back to the
   name its theme file gives, and says so.
6. **Pictures named otherwise are passed over.** A file in `wallpapers/`
   that is not `<n>-<name>.jpg`, or a link, is not used, and `theme check`
   says how to name it; the theme is not refused.

## Consequences

- Making a theme is making a folder. The switcher shows a theme copied in
  within the time it takes to read its file (a few milliseconds), with
  no command; one renamed or removed leaves as fast.
- One small process per session, asleep until the themes folder changes.
- A theme folder from a download, a git checkout or a file manager is
  usable as it is, extra files and all.
- `install::check_tree` stays the strict look a copy is held to (and a
  theme sent to Simurvan itself); `install::look` is the lenient one an
  install uses. `import` returns what it left out.
- Not tested here: the shell's runtime (Quickshell) taking the lines; the
  QML is checked by the shell tests, the watcher end to end by
  `crates/simurvan-cli/tests/theme_watch.rs`.

## Fast paths (2026-12-31)

Saman asked for the theme subsystem to be as fast as it can be. Measured
first (`theme set`, `theme apply`, `theme list --json`, `theme render
quickshell --chosen`, in a debug build), the one slow step was the lock
screen's still: a switch to a theme with a 3840x2160 picture decoded the
JPEG and wrote it again as PNG before the switch returned (3.4 to 4 s in a
debug build here, against 40 to 60 ms for a theme without a picture).

1. **The still after the switch.** `theme apply` makes the still inline
   only when that costs nothing (a frame of the shell's, kept byte for
   byte; the colour; a still already made from the same picture). One
   that would decode a picture is made after the apply by `simurvan theme
   still --quiet` in a process of its own, at `nice 10`, exactly as the
   lock's guard runs it before each lock. Until it is there, the lock
   screen's file names the picture itself, as it does when no still can
   be made (ADR 0357), so the lock screen is never wrong, only a PNG
   short. Once made (`--after-apply`), the lock screen's file is written
   again to name it, under the apply lock and only when the file is
   still the one that apply wrote, so a theme worn since is never
   touched; the record of what simurvan wrote is written with it, so
   the next switch never takes it for the person's edit. The still is
   decoded holding no lock and written under the apply lock, only while
   the lock screen's file is still what the apply wrote for its theme:
   a switch meanwhile never waits for the picture, and a still of the
   theme worn before never replaces the new one's. The apply names its
   theme to the job (`--theme`), so `theme apply --theme X` gets X's
   still, made from X as it was worn (dressed, or lifted where it does
   not read). While a still is put off the lock screen never names the
   one kept from before, even of a theme of the same name whose picture
   changed; and a frame of the shell's cut short, passed over for the
   picture, counts as the picture (Greptile on #486).
2. **A film from its first frame.** A film is shown from the first frame
   its output was given, not from the player's "playing", so the moving
   layer never covers the picture with an empty output (a black flash on
   each start); until that frame the picture, the film's still, is what
   is seen.

Already so, and kept: the desktop's picture is decoded off the shell's
thread at the screen's size (`asynchronous`, `sourceSize`); the
Appearance page lists picture names and decodes only the one it shows, at
150 px high; the Themes room draws its cards in colours, with no picture
to decode; `theme apply` writes nothing when nothing changed (ADR 0380);
the watcher reads a theme again only when its stamp changed.
