# 0074. From the password to the desktop: one picture, a real progress line, faster than the third-party distro

- Status: proposed (2026-12-09); decision 3 amended by [0079](0079-the-covers-first-frame-is-the-login-screens-picture-of-it.md) (the cover's first frame is the login screen's picture of it)
- Date: 2026-12-09
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decisions 4 and 5 (no motes while greetd checks; no light spreading into the theme's base: the field becomes the progress line); [0040](0040-one-night-from-boot-screen-to-login.md) decision 7 (the desktop's Hyprland paints Zafaran night first, not the theme's base); builds hop `leave` of [0041](0041-the-boot-screen-hands-its-frame-on.md) / [0049](0049-the-handoffs-first-hops.md)

## Context

Saman, 2026-12-09, with a phone recording of a third-party distro 4.6 login on
real hardware: we must be faster than it, a record. The target is
Return to the complete desktop in at most 2 s, as one picture.

What the recording shows (30 fps; the third-party distro learned from, nothing of its
code, art or numbers reused):

| From Return | Third-party distro 4.6 |
|---|---|
| The field | becomes a short progress track under the logo at once |
| The line | fills in steps, not on a clock, ~0.3 to ~7.4 s |
| Wallpaper first seen | ~7.5 s |
| Dock first seen | ~8.5 s (the wallpaper alone for about a second) |
| Cover to desktop | one cross-fade of ~0.25 s, only ever lighter |
| Dark frame | none at 30 fps |

The third-party distro's own documentation says the greeter to desktop hop is the one it
does not cover: when the greeter's compositor exits, logind puts the VT
back in text mode and the console takes the display until the session's
compositor modesets (its boot-splash documentation, "Limits", and a
tracked issue).

Simurvan before this, on the CI VM (ISO E2E install job, boot 1, from
the password typed to the shell's island and rail in `hyprctl layers`):
runs 47506580623, 47508992794 and 47513772777 took 3.95, 4.15 and 3.63 s
(`handoff.tsv`, marks `typed` and `E2E-DESKTOP-SHOWN`), and the screen
went from the login screen's light to one black frame, the console's
night (with text for a frame) for about 1.5 s, then the desktop: three
pictures, not one (ADR 0048, Measured).

## Decision

1. **The field becomes the line.** From Return the feathers, the lock and
   the eye fade, the hairline draws in to its resting length and becomes
   a dim track, filled from its left end by what has really happened of
   the desktop's start, never by a clock (`shell/greeter/Handoff.js`:
   eight steps with weights, the line's length their sum, never
   shrinking: PAM accepted, greetd launched, the desktop's compositor
   draws, the shell loaded, the colours read, and the wallpaper, island
   and rail on every screen). A wrong password brings the field back.
   No wait of the greeter's own: greetd gets the session at once.
2. **The login screen leaves its last frame.** Simurvan's Hyprland
   (`packaging/hyprland/leave-frame.patch`, 0.57.2-2.3): with
   `SIMURVAN_LEAVE_FRAME` set, an exiting Hyprland closes the
   framebuffer each lit CRTC shows (`DRM_IOCTL_MODE_CLOSEFB`, Linux 6.8)
   and skips the backend teardown that commits outputs off; nothing
   closed (old kernel, nothing lit) or the variable unset is upstream's
   exit. The greeter asks its Hyprland to exit with its window still
   mapped (`launch(..., false)`, `$SIMURVAN_GREETER_STATE/launched`, which
   `bin/greeter` and `greeter/hyprland.lua` read as a login, never as a
   failure). `bin/leave-frame` decides where it is set (decision 6).
3. **The desktop starts behind its cover.** The shell's
   `greeter/HandoffCover.qml` (an overlay layer `simurvan-cover`, no
   input, in a session `bin/session` started with `SIMURVAN_HANDOFF=1`,
   once a session) draws the login screen's picture again from the
   shell's first frame: Zafaran night, the Simurgh held where the login
   screen drew it, the same track at the same place, carried on from the
   greeter's steps. The desktop's Hyprland paints Zafaran night itself
   (`COMPOSITOR_NIGHT` in `simurvan theme render hyprland`, every theme),
   and the theme's base is a layer of the shell's own
   (`shell/bar/Wallpaper.qml`, a colour: nothing to decode). The
   wallpaper, island and rail are made together beneath the cover; when
   every one is on every screen, the cover fades in one monotonic
   cross-fade of 250 ms (at once with reduced motion). Never a wallpaper
   alone, never a bar alone. A shell that never says it is ready is shown
   as it is after 8 s (`Handoff.coverLimit`).
4. **Logout is the same, backwards.** The power page's logout fades the
   cover in over the desktop with the line full, then Hyprland exits
   leaving that frame for the login screen.
5. **Speed is measured on every machine, and gated in CI.** The cover
   logs one line when it goes (`journalctl -t simurvan-handoff`):
   `SIMURVAN-HANDOFF enter-to-desktop=MS steps=NAME:MS,...` from Return
   (`SIMURVAN_ENTER_AT`, handed to greetd by the login screen) to the
   desktop's first complete frame. The ISO E2E guest says it as
   `E2E-TIME enter-to-desktop MS`; `e2e_login_verdict`
   (`tests/e2e/handoff-lib.sh`) fails the run when it is over
   `E2E_ENTER_GATE_MS` (4500, just above main's measured 3.6 to 4.2 s)
   or when `check_handoff.py --login` finds a screen from the password to
   the desktop that is black, the console with text, darker than the
   login screen's background, a light flash before the cover, or a
   cross-fade that darkens again. Always a check, never a measurement.
   While the password is typed, `simurvan-login-prewarm.service`
   (`bin/login-prewarm`, idle I/O and CPU, at most 256 MiB, once a boot)
   reads the desktop's first files into the page cache, so a cold disk
   is no part of the time.
6. **Fallbacks.**
   - **NVIDIA** (`nvidia-drm` drives a display): no frame is left
     (`bin/leave-frame`): flips around a handoff time out on some driver
     versions (a reported driver issue) and a closed framebuffer on its planes is
     not proven. The upstream exit; the cover and the line still carry
     the picture once the desktop draws.
   - **VMware SVGA** (vmwgfx refused, simpledrm on `nomodeset`, ADR
     0052): the frame is left as on any other card (simpledrm has
     CLOSEFB through the DRM core); not yet proven there, so the
     gpu-x86_64 `vmware` job keeps judging that screen, and
     `simurvan.handoff=off` is the way out if it misbehaves.
   - **10-bit or wide-gamut outputs**: a monitor rule that changes the
     format forces a modeset, so one frame of the compositor's night may
     show between the two pictures; never black, and the gate's floor is
     that night.
   - **`simurvan.handoff=off`** on the kernel command line turns decision
     2 off on any machine where a left frame misbehaves.
   - A kernel without CLOSEFB (before 6.8) closes nothing and exits as
     upstream does.

## The gap left: logind's text mode, about 1.5 s of flat night

When the greeter's Hyprland (its session's logind controller) lets go,
logind restores the VT (`session_drop_controller` →
`session_restore_vt` → `vt_restore`: `KD_TEXT`, the keyboard,
`VT_AUTO`) before greetd starts the person's session. In text mode the
console redraws and modesets its own framebuffer, so the frame decision 2
left is replaced by the console's night (cleared by greetd) until the
desktop's Hyprland modesets and its shell's cover draws: about 1.5 s on
the CI VM, the bird and the line gone and back. ADR 0049's greetd patch
(`keep_graphics_mode`) does not reach this: it only skips greetd's own
`KDSETMODE KD_TEXT` before each session; logind's restore of the
greeter session, after the greeter's compositor exits, is a different
process (ADR 0049, point 4). The night is the login screen's background,
so `check_handoff.py --login` passes it; the bird missing is visible.

Not done in this pass: every bounded way out changes who holds the
display at a step where a failure must still end at a text login, and
none can be shown safe without a VM run. The next step, in order:

1. A **holder** (`simurvan-login-hold.service`, root, started by
   greetd's session wrapper before the greeter's Hyprland exits): opens
   each non-NVIDIA DRM card, drops master, and lets go when the desktop's
   Hyprland has its devices (logind's `TakeDevice`) or after 10 s; so the
   last close never runs `drm_lastclose`, which restores the console's
   framebuffer.
2. The **console unbound from the VT** for the switch
   (`/sys/class/vtconsole/vtcon1/bind` = 0 while the holder holds), so
   logind's `KD_TEXT` reaches the dummy console and draws nothing; bound
   again by the holder's exit, by `simurvan-text-login.service` and by
   every text-login path (ADR 0050, 0056), first.
3. **`adopt`** (ADR 0041 decision 3): Simurvan's aquamarine adopts a lit
   CRTC in the wanted mode without a modeset (`SIMURVAN_ADOPT_FRAME`), so
   the desktop's Hyprland shows the frame left until its cover draws the
   same picture.
4. Proof: the ISO E2E's frames from the password to the desktop with no
   `night` screen at all (`check_handoff.py --login` then also refuses
   the flat night), on `-vga std`, virtio-gpu and the `vmware` job.

The alternative, a logind patch that skips the restore for a session
whose next session follows on the same VT, means carrying systemd; it is
held back unless the three above fail.

## Measured

- Before (main, CI VM): 3.95, 4.15, 3.63 s from the password typed to the
  shell's layers; one black frame and about 1.5 s of night between.
- After: the first ISO E2E run of this branch gives the number
  (`E2E-TIME enter-to-desktop`, and the steps in the `NOTE handoff
  speed` line). Not yet run when this was written.
- The gate goes down from 4500 ms toward 2000 ms: after the first green
  run, to that run's number plus 25 %, rounded up to 250 ms; then again
  with each change that makes it faster, never up without a new ADR.
  Saman's target: Return to the complete desktop in at most 2 s on the CI
  VM, against the third-party distro's ~8.5 s on real hardware.

## Consequences

- The login screen no longer spreads into the theme's base: from the
  password on, the screen is the night, the bird and the line, then the
  desktop, complete, in one fade.
- Every theme's Hyprland starts on Zafaran night; the theme's base is the
  shell's wallpaper layer (a shell that does not start shows the night,
  not the base).
- A slower login fails CI instead of being noticed by eye.

## Test

- `tests/shell_logic_test.sh`: `Handoff.js` (weights sum to 1, the line
  never shrinks, complete only with every step, the fade 250 ms, none
  with reduced motion, the track's width).
- `tests/greeter_test.sh`: the field becomes the line, the greeter
  launches at once and leaves with its window mapped, the cover's layer,
  its steps and speed line, logout through the cover.
- `tests/hyprland_patch_test.sh`: `leave-frame.patch` on the exact source
  (with aquamarine's headers), its log line and variable in the build's
  check.
- `tests/handoff_test.sh`: `bin/leave-frame` (NVIDIA, `simurvan.handoff=off`),
  hop `leave`, `check_handoff.py --login` (good, dark, flash, darkening
  fade, text, sparse, main's real span refused), `e2e_login_verdict`
  (fast, slow, silent, dark, unwatched).
- `tests/package_test.sh`: the new files are packaged.
- `simurvan-theme` and `simurvan-cli` tests: `COMPOSITOR_NIGHT` in every
  theme's Hyprland.
- CI: the ISO E2E install job gates on decision 5; the dual-boot job
  reports the same verdict in its log without failing on it.

## Amendment, 2026-12-09: nothing before the cover

The first ISO E2E run of this branch (dual-boot job, run 48300568058,
`handoff.tsv`, `shots/boot1-handoff-*.png`) failed decision 5's check:
after the password, the console's night (the gap above), then the
desktop's Hyprland's first frames, its night with a large cursor, then the
theme's light for 0.5 s with only a cursor on it, then the cover, then the
desktop. Two causes, both in decision 3's code:

1. **The wallpaper drew before the cover.** Each shell window maps as soon
   as it has drawn; the wallpaper (`shell/bar/Wallpaper.qml`) is one colour
   and drew about 0.6 s before the cover could draw the bird and the line.
   The compositor's night was right; the shell's own light layer came
   first. The wallpaper now keeps its colour back (transparent: the
   compositor's night shows) while the desktop is held (`Ui.desktopHeld`,
   true from the shell's start in a session `bin/session` started), and
   says its step only once its colour is there. The cover lets go when its
   window has swapped its first frame on every screen (`frameSwapped`), at
   once when it shows no cover, and when it leaves its first phase (its
   8 s limit or the reveal), so a cover that never draws still ends on the
   desktop.
2. **A cursor before the cover.** Hyprland draws its own cursor before any
   surface is under the pointer (the large one), then the shell's. In a
   session greetd started the desktop's Hyprland now hides the cursor
   (`cursor.invisible`, `system/usr/share/simurvan/hypr/look.lua`) until
   the cover's layer (`simurvan-cover`) closes, or after 10 s when no cover
   comes; once a session (`$XDG_RUNTIME_DIR/simurvan-handoff-done`, which
   the cover leaves), so a config reload later never hides it again.
   Upstream applies `cursor:invisible` on a 500 ms ticker, after
   `startCompositor` has set the first cursor, so it would still be drawn
   on the first frames: Simurvan's Hyprland 0.57.2-2.3 adds
   `packaging/hyprland/cursor-first-frame.patch`, which asks for the
   cursor's mode once before that first cursor (nothing changes when the
   option is unset; it logs `[simurvan] cursor hidden from the first
   frame`).

The check is unchanged: it still refuses a light screen before the last
dark one and the console with text. The gap above (logind's text mode) is
still not done.

Test: `tests/hypr_lua_check.py` (the cursor hidden in such a session, back
when the cover's layer closes and not another, back after the 10 s timer,
never once the handoff is done, untouched outside it);
`tests/shell_logic_test.sh` (the wallpaper waits for `Ui.desktopHeld`, the
cover releases it on its first swapped frame, no cover holds nothing);
`tests/hyprland_patch_test.sh` (the fourth patch on the exact source, the
mode asked for before the first cursor, its line in the PKGBUILD's check).

## Amendment, 2026-12-09: a gate per runner CPU class; the desktop complete by the cover's own word

ISO E2E run 48349861918 (this branch at 4b2a13c) failed two jobs that
were green on run 48318704876 (235fe41). Between the two, only the live
ISO's handover changed (`boot-screen`, `console-text`, `iso/build.sh`'s
checks, a comment in the installer): nothing of the installed system.

1. **The install job: 5284 ms against the gate of 4500 ms.** Its runner
   was an AMD EPYC 7763; the green run's an AMD EPYC 9V45 (the `cpu` row
   of `timings.tsv`, `tests/ci/host-cpu.sh`). The VM runs on the host's
   CPU and draws in software, and every step of the desktop's start was
   1.76 to 1.89 times slower on the 7763:

   | step (ms from Return) | AMD EPYC 9V45, run 48318704876 | AMD EPYC 7763, run 48349861918 | ratio |
   |---|---|---|---|
   | compositor | 1672 | 3163 | 1.89 |
   | shell | 1747 | 3276 | 1.88 |
   | island | 1747 | 3276 | 1.88 |
   | rail | 1713 | 3209 | 1.87 |
   | wallpaper (after the cover's first frame) | 2565 | 4505 | 1.76 |
   | enter-to-desktop | 3330 | 5284 | 1.59 |

   The last 765 and 779 ms (the wallpaper to the end of the fade) are the
   same on both. The 7763's other run of this work (05dfc21, run
   48300568058, before the amendment "nothing before the cover") gave
   compositor 3211 and shell 3403 ms: the same class, the same numbers.
   The boot is slower there too (the login screen risen at 14.61 s
   against 9.28 s). One number for every runner held the 7763 to what
   only a faster class can do, which ADR 0051 already refused for the
   install's count. So **the gate is per runner CPU class**, as the
   install's budget is: `E2E_ENTER_GATES_MS` in `tests/e2e/handoff-lib.sh`,
   picked by the `cpu` row of the run's `timings.tsv`
   (`e2e_login_verdict TSV LOG TIMINGS`). Each class's gate is this ADR's
   rule ("Measured": the first green run plus 25 %, rounded up to 250 ms)
   applied to that class's first run of this tree: AMD EPYC 9V45 3330 ms
   → **4250 ms** (lowered from 4500), AMD EPYC 7763 5284 ms → **6750 ms**,
   and (ADR 0305) AMD EPYC 9V74, run 51566237201 attempt 2 on 64467d3,
   4636 ms → **6000 ms**.
   A class not listed, or a run with no `cpu` row (the dual-boot job),
   stays held to `E2E_ENTER_GATE_MS`, 4500 ms. A gate goes down with three
   runs of its class under the lower number; up only with the run that
   made it necessary, written here. The 7763's gate is a measure of that
   runner, not a target: Saman's target stays 2 s, and the 7763's 3.2 s
   to the desktop's compositor (greetd, the session, Hyprland's start) is
   where its time goes.

2. **The GPU job's gles2 case: `desktop-gles.png` with no rail and no
   island**, though the guest said "the island and the rail are on the
   screen". Its most common colour, rgb(225, 223, 217), is the desktop's
   rgb(246, 243, 236) under 9.5 % of the cover's night rgb(26, 29, 36):
   the screen was taken during the cover's fade. The guests took "the
   cover's layer not listed" for "the cover gone"; it is not listed
   before its window has drawn its first frame either, and on a slow CPU
   the island and the rail are listed a second and more before that. The
   install job shows the same: its guest said `E2E-DESKTOP-SHOWN` 4.19 s
   after the password (2.32 s on run 48318704876, where the frame watcher
   first saw the desktop's light 3.22 s after the password: after the
   mark), while the cover went at 5.28 s. So the guests wait for **the
   cover's own word**: `$XDG_RUNTIME_DIR/simurvan-handoff-done`, which the
   cover leaves as its windows close (`revealed()`), with the island and
   the rail listed and the cover not (`e2e_desktop_complete` in
   `handoff-lib.sh`, used by `iso-guest.sh` and `dual-guest.sh`;
   `gpu-guest.sh`'s `shell_drawn` the same). `E2E-TIME
   login-to-shell-layers` stays what its budget measures, the login to
   both shell layers listed, timed apart from the cover's going.

The guest's own number (`SIMURVAN-HANDOFF enter-to-desktop`) was the
sound one: it runs from the login screen's `login()` on Return
(`SIMURVAN_ENTER_AT`) to the end of the cover's fade, the desktop
complete; the runner's `typed` mark is taken just after the last key (Return, then an 80 ms pause), so the
two clocks start about 0.1 s apart. The difference with the frame
watcher's span was its end mark, the early `E2E-DESKTOP-SHOWN` above.

Test: `tests/handoff_test.sh` (the gate per class: 5284 ms passes on the
7763 and fails on the 9V45, a class without a gate and a run without a
`cpu` row are held to 4500 ms, every gate under 7.5 s and written here;
`e2e_desktop_complete` on `hyprctl layers` as printed and as `-j`: the
island and the rail before the cover's first frame are not complete, nor
the cover up, nor its mark with its layer still listed; the wiring in
`iso-guest.sh`, `gpu-guest.sh` and `iso-x86_64.sh`).
