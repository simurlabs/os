# 0181. From the password to the desktop the screen is never black: the login screen's frame is held until the cover

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Builds: the "gap left" of [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (its next step 1 to 3) and the session's half of hop `adopt` of [0041](0041-the-boot-screen-hands-its-frame-on.md) / [0076](0076-the-greeter-adopts-the-boot-screens-frame.md); amends [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) (its patch also ends Hyprland's start-up zoom when the hold ends)
- Amends: [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) decision 5 (`check_handoff.py --login` also refuses any screen without the Simurgh before the cover's fade, so the night alone no longer passes); [0048](0048-the-handoff-proven-before-it-is-built.md) decision 3 (one more hop, `splash_hold`, a fact of the running boot)

## Context

Saman, 2026-12-16: once the password is typed and Enter pressed, the
screen must never go black; from there one fade, straight to the
desktop.

ADRs 0074, 0076 and 0079 intend exactly that: the login screen's Hyprland
leaves its last frame on the display (`leave-frame.patch`), the desktop
starts behind a cover that draws the same picture
(`shell/greeter/HandoffCover.qml`), and the cover fades once into the
complete desktop. ADR 0074 named the one hop it did not build ("the gap
left"), and the frames show it is still there.

Main 45d3768e, ISO E2E run 49616659684, install job, boot 1
(`handoff.tsv`, QEMU's screen every 0.1 s; `SIMURVAN-HANDOFF
enter-to-desktop=2964`):

| s after QEMU start | screen |
|---|---|
| 39.46 | the login screen (`typed`) |
| 39.64 to 41.49 | 15 screens of the night alone, rgb(26, 29, 36), no bird: 1.99 s |
| 41.62 | the island and the rail on the night, no cover, no bird |
| 41.79 | the cover (the bird held, the track) |
| 41.92 to 42.33 | the fade |
| 42.46 | the desktop |

On a real screen rgb(26, 29, 36) with nothing on it is black: the bird
and the line vanish for two seconds. `check_handoff.py --login` passed it,
because it took the night for the login screen's background.

Where the black comes from, hop by hop (Linux 6.x, systemd's logind,
greetd 0.10.3, Simurvan's Hyprland 0.57.2):

1. **The last close of the DRM device.** When the login screen's
   Hyprland exits, it is the last process with the card open (the
   splash hold of ADR 0076 let go when the login screen came up). The
   kernel then gives the display back to its console (`drm_lastclose` →
   the fbdev helper's restore): the framebuffer `leave-frame.patch`
   closed with `CLOSEFB` is replaced by the console's.
2. **logind's text mode.** The login screen's Hyprland was its logind
   session's controller; when it goes, logind restores the VT
   (`session_restore_vt` → `KD_TEXT`). With the framebuffer console bound
   to the VT that unblanks it (`fbcon_blank` → `fb_set_par` →
   `drm_fb_helper_set_par`), and with no DRM master the console commits
   its own mode and framebuffer: the night, cleared by greetd. greetd's
   own `KDSETMODE` is already skipped (`keep_graphics_mode`, ADR 0049);
   this one is logind's.
3. **The desktop's Hyprland modesets with its background.** It did not
   ask to keep what the display shows (`SIMURVAN_ADOPT_FRAME` was set
   for the login screen's Hyprland only; the guest said `adopt=no`), so
   its first frame is `misc:background_color`, the same night.
4. **The desktop's pieces before the cover.** Each shell window maps as
   soon as it has drawn: the island and the rail drew before the cover
   (41.62 s). ADR 0074's "nothing before the cover" holds the wallpaper
   back, not them.

5. **The desktop's first frames, zoomed.** Found once 1 to 4 were held
   (this change's first push, 57ff4407, ISO E2E run 49665373701, dual-boot
   job, boot 1): from the login screen's frame (56.45 s) the next two
   screens (56.58 and 56.73 s) showed the cover's bird twice its size,
   centred on the screen (566 px wide instead of 282, its top at 80 px
   instead of 240), then 1.31x (56.85 s), 1.11x and 1.03x as the fade
   began. Hyprland 0.57.2 zooms every new display in (the `monitorAdded`
   animation): `CMonitor::onConnect` sets the zoom's progress to 0, the
   first five presented frames are drawn at `2 - progress` = 2x about the
   centre (`CMonitorZoomController::zoomFactor`), and then it eases to 1x.
   Upstream draws only the background in those frames, so nobody sees it;
   with the frame held (ADR 0076's patch, decision 3) the first frames
   drawn are the cover's, so the zoom is the bird jumping to twice its
   size and shrinking back. `check_handoff.py --login` took those two
   screens for screens without the Simurgh ("dark": the bird it looks for
   is not where the login screen drew it), rightly. The login screen's
   own Hyprland does the same over the boot screen's frame (one screen at
   48.03 s in that run, the bird twice its size above the username
   field); its animations are off, so it lasts the five frames only.

greetd starts the person's session only after the login screen's
process has exited (`context.rs`: the scheduled session starts on the
greeter's exit), so hops 1 and 2 happen on every login, whatever the
speed.

## Decision

1. **Root holds the display across the switch.**
   `simurvan-login-hold@UID.service` (`bin/login-hold`, root,
   `Type=notify`) opens each display card the login screen's processes
   hold (its Hyprland is the DRM master then, so the open never becomes
   one; never NVIDIA's, never a render node), unbinds the framebuffer
   console from the VTs (`/sys/class/vtconsole/*/bind` = 0, the entries
   named "frame buffer"), and only then says it is ready. The login
   screen's exit is then not the last close (hop 1), and logind's
   `KD_TEXT` reaches the dummy console, which draws nothing (hop 2). It
   lets go and binds the console again as soon as a process of the
   person UID holds one of those cards (their Hyprland, given it by logind
   as the DRM master, so the console can no longer modeset), after 10 s,
   or when stopped; its `ExecStopPost` binds it again too, and the text
   login does it first (`simurvan-text-login.service`). The watch reads
   `/proc` every 20 ms without a fork (`[[ fd -ef card ]]`), only while
   a login is under way. Finding the login screen's cards is the same
   stat comparison, never a command per descriptor: it is on the
   password's path (greetd waits for the account step), and with a
   `readlink` for each of the login screen's few hundred descriptors the
   hold took 1.12 s to be ready on the CI VM (57ff4407, install job:
   enter-to-desktop 4343 ms against main's 2964). It logs how long it
   took ("ready N ms after it started").
2. **It is started by greetd's PAM account step, before the login screen
   is told.** greetd runs `pam_authenticate`, `pam_acct_mgmt` and
   `pam_setcred` as root in its session worker, then tells the login
   screen the password was right (`worker.rs`). Simurvan's greetd
   configuration names its own PAM service, `simurvan-login`
   (`/etc/pam.d/simurvan-login`): greetd's own stack (`include greetd`;
   the account step as a bare `substack`, so nothing in it can skip what
   follows; PAM reads `include` and `substack` only as the whole control)
   and then `account optional pam_exec.so quiet
   /usr/share/simurvan/bin/login-hold arm`, which starts the hold for
   `PAM_USER` and waits for it (3 s at most). A wrong password never gets
   there (greetd stops at `pam_authenticate`); an account refused after
   it still runs the step and nothing follows: the login screen stays,
   and the hold lets go after its 10 s. The step never refuses a login. The login screen's own session
   keeps `/etc/pam.d/greetd` (`default_session.service`). The trigger is
   root's and greetd's: nothing the login screen (user `greeter`, ADR
   0055) writes starts it or steers it.
3. **The desktop's Hyprland keeps the frame until the cover.**
   `bin/session` sets `SIMURVAN_ADOPT_FRAME=simurvan-cover` where
   `bin/leave-frame` says frames are handed on: ADR 0076's
   `adopt-frame.patch` copies what the display shows into the first
   modeset's buffer and draws nothing until the cover's layer is mapped
   (5 s at most). Hops 3 and 4 go with it: the island and the rail are
   drawn only under the cover. `hypr/look.lua` clears the variable once
   the handoff is over (`simurvan.handoff.pending()` false), so a
   Hyprland started again in that session (`start-hyprland` after a
   crash) never waits for a cover that does not come.
4. **No start-up zoom over a frame held.** `adopt-frame.patch`
   (Simurvan's Hyprland 0.57.2-2.5) finishes the zoom when its hold ends,
   on every display it holds: the progress warped to 1 and the five
   frames counted as done (`m_zoomAnimProgress->setValueAndWarp(1.F)`,
   `m_zoomAnimFrameCounter = 5`), logged "drawn at its own size, no
   start-up zoom". The first frame drawn is then the layer waited for
   (the cover, the login screen) at its own size, the same pixels as the
   frame held. Without `SIMURVAN_ADOPT_FRAME` nothing changes; a display
   connected later zooms in as upstream does. Hop `adopt` reads `yes`
   only for a Hyprland that carries it. Not a config switch: turning the
   `monitorAdded` animation off still draws the first five frames at 2x.
5. **The check.** `check_handoff.py --login` (ADR 0074's gate, the
   install and dual-boot jobs) also fails when any screen from the
   password to the last screen showing the Simurgh (the cover, before
   its fade) does not show it: the night alone, black, the console, or
   the desktop's pieces on the night, or the bird not where the login
   screen drew it (hop 5's zoom). It says how many, how many of them
   black or near-black, and for how long the bird was gone. Main's frames
   above fail it ("16 screen(s) without the Simurgh, 15 of them black or
   near-black ... the bird gone at 39.64 s, back 2.15 s later";
   `tests/handoff_test.sh` keeps them).
6. **The hop model says what the boot really did.** With decision 3 every
   hop of ADR 0048 the files carry reads `yes`, which turns
   `check_handoff.py --held` (both spans) into a failing check. Its first
   span, the boot screen to the login screen, still shows the night on
   the CI VM: there Plymouth draws on `/dev/fb0`, so ADR 0076's splash
   hold finds none of its cards ("no display device to hold", every boot
   of run 49616659684). That is a separate defect of the boot's path, not
   of this one. So the guest also says `splash_hold`, whether the boot's
   hold said it held a device (its journal); until it does, that span
   stays a measurement. The password's span is decision 5's, always a
   check.

## Fallbacks

- NVIDIA, `simurvan.handoff=off`: `bin/leave-frame` says no; neither the
  hold (its `ExecCondition` and `arm`) nor the adoption is asked for:
  the upstream exits as before.
- No framebuffer console (a kernel without fbcon): nothing to unbind; the
  devices are still held. A console that cannot be unbound: nothing is
  held, the console is bound again, the login is as before.
- A text login through greetd, or a login screen not on a card: nothing
  of the login screen's holds a card, so nothing is held.
- The copy refused (a buffer that does not map, another size, tiling):
  ADR 0076's patch paints the background instead, so from the desktop's
  modeset to the cover the screen is the night, as before, but never the
  console's text or black. QEMU's `bochs-drm` and `virtio-gpu` share dumb
  buffers; GPUs whose Hyprland buffers are tiled may land here, to be
  measured on hardware.
- A login that never reaches the desktop: after 10 s the console is bound
  again and the text login is reachable as before (ADR 0050).

## Risks

- Open, needs a hardware test: GPUs whose Hyprland buffers are tiled
  (ADR 0076's copy refuses anything but one linear 32-bit RGB plane) get
  no copy of the login screen's frame at the desktop's modeset. There the
  screen from the desktop's modeset to the cover is the plain night
  (`misc:background_color`, rgb(26, 29, 36)) for the cover's start, about
  1 s on the CI VM: no console, never black, but the bird is gone until
  the cover draws it. The CI VM (`bochs-drm`, `virtio-gpu`) always gets
  the copy, so only real hardware (Intel with Y/CCS tiling, AMD with
  DCC) says how often this happens; until then it is a fallback, not a
  promise.
- The PAM service name is now `simurvan-login`; greetd refuses to start
  without its file, and the text login takes tty1 (ADR 0050). The
  simurvan package ships both, the file is in its `backup=`.
- While the hold has the console unbound (from the password to the
  desktop's first device, about 2 s; 10 s at most), a VT switch shows no
  console text.
- The hold opens the cards while the login screen's Hyprland is the DRM
  master. Were it not (the VT switched away during the PAM step), the
  hold would become a master, the desktop's Hyprland could not take the
  card, and would get it 10 s later when the hold lets go.

## Measured

On the CI VM (ISO E2E install job, boot 1), main against this change: the
screens from the password to the desktop (black or near-black count, the
bird gone for how long) and `SIMURVAN-HANDOFF enter-to-desktop`. The
numbers of the PR's runs are in the pull request; the hold adds a
`systemctl start` (a unit that opens a card and writes one sysfs file) to
the account step.

## Tests

- `tests/handoff_test.sh`: `check_handoff.py --login` refuses the night
  alone between the compositors, the desktop's pieces before the cover, no
  bird at all, and main's real frames of run 49616659684 with the reason
  named; the login as designed passes; hop `adopt` now `yes` with the
  session's side, hop `splash_hold` from the journal.
- `tests/greeter_test.sh`: `bin/login-hold`'s cards (the login screen's
  only, never NVIDIA's, a render node, another person's or root's), ready
  once it holds, the console unbound and bound again on the desktop's
  device, at its limit and when stopped; nothing held, nothing unbound;
  `arm` only for a person in the account step where frames are handed on,
  never refusing; the unit, the PAM file, greetd's two services, the text
  login's first step.
- `tests/hyprland_patch_test.sh`: the hold's end finishes the start-up
  zoom on every display (fails on 0.57.2-2.4's patch), the zoom is still
  upstream's (2x while starting, five frames counted on present), the
  PKGBUILD's `check()` looks for its line; `tests/handoff_test.sh`: hop
  `adopt` is `no` for a Hyprland that adopts but still zooms.
- `tests/hypr_lua_check.py`: the request stands while the handoff is
  pending, is cleared once it is over, and nothing is cleared that was not
  asked.
- `tests/boot_screen_test.sh`: the hold's hardening; `tests/package_test.sh`:
  the new files packaged.
- CI: ISO E2E, the install and dual-boot jobs' login verdict.
