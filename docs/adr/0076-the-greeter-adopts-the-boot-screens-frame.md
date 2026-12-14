# 0076. The login screen starts behind the boot screen's frame; the desktop does not share the login screen's compositor

- Status: proposed (2026-12-09); decision 5 amended by [0079](0079-the-covers-first-frame-is-the-login-screens-picture-of-it.md) (the greeter also leaves the cover's picture, which the session reads)
- Date: 2026-12-09
- Builds: the greeter's half of hop `adopt` of [0041](0041-the-boot-screen-hands-its-frame-on.md) decision 3 (the session's half stays to come, so the hop still reads `no` in [0048](0048-the-handoff-proven-before-it-is-built.md)'s probe and the strict judge stays off); the "holder" of [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md)'s next step, for the boot screen's exit only
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) (the login screen fades in over the night only when the boot screen's frame was not kept); [0014](0014-graphical-login.md)'s greeter caches (kept from boot to boot)

## Context

Saman, 2026-12-09: beat the third-party distro's login record, from the boot screen to
the desktop in 2 to 3 s, with proof, quality and a clean implementation;
nothing may break; no fixed sleep, wait for events.

Measured before this (a login comparison study, PR #172's Install job
148473807326, run 48349861918, 13 boots; QEMU/KVM, 4 vCPU, Mesa llvmpipe):

| Span | Median (range) |
|---|---|
| plymouth-quit done to the greeter's "on the screen" record | 2.472 s (2.272 to 2.968) |
| ... Hyprland's "Welcome" to qs launched | 0.965 s |
| ... qs launched to greeter.qml loaded | 0.534 s |
| ... loaded to the record (bin/greeter looks every 0.5 s) | 0.348 s |
| Return to the desktop (`E2E-TIME enter-to-desktop`, 2 runs) | 3330 ms (EPYC 9V45), 5284 ms (EPYC 7763) |
| ... of which the desktop's compositor and its shell's cover | 1672 / 3163 ms |

And on the screen (boot 1's frame track, `handoff.tsv`, aligned with the
journal through the `typed` mark): the bird goes at the very moment
plymouth-quit ends, and the night stays for about 2.5 s until the login
screen rises. Plymouth quits retaining its splash and closes (CLOSEFB) its
last framebuffer, so the frame could stay; it does not, because plymouthd
is the last process with the DRM device open, and the kernel's last close
(`drm_lastclose` → the fbdev helper's restore) puts its console's
framebuffer back: the night ADR 0040 painted. The greeter's Hyprland then
modesets about a second later with a buffer of its own background
(`first-frame-background.patch`) and draws the night until the login
screen maps its layer, which then fades in over the night.

The task named four things to look at; what the sources showed for each:

1. **The desktop reusing the login screen's compositor.** The login
   screen's Hyprland runs as the user `greeter`, in the greeter's logind
   session, with DRM master through that session, and with the greeter's
   processes (Quickshell, its shell commands) as its clients. A compositor
   sees every pixel its clients draw and every key typed to them, and can
   inject input into them. Handing it to the person's session would make
   the `greeter` account (the least trusted, the one facing the keyboard
   before anyone is authenticated) the owner of the person's desktop:
   their screen, their keystrokes, their clipboard. It cannot change user
   either: its devices are logind's grant to the greeter's session, its
   sockets and its runtime directory are the greeter's. GDM, SDDM and
   greetd's own design keep the two compositors apart for this reason.
   **Rejected.** The one design that removes the second cold start
   entirely without that is to start the person's own desktop before the
   password, locked (a lock screen in the person's compositor, as after a
   suspend; the third-party distro's autologin plus its disk passphrase is close to it).
   That changes who is running what before anyone has authenticated (the
   person's services, their home's files open, on a machine whose disk may
   not be encrypted), which is Saman's decision, not this ADR's: set out
   in "Not in this decision".
2. **The greeter started while the Simurgh is up.** The greeter's own cold
   start (Hyprland about 1 s on llvmpipe, Quickshell and greeter.qml about
   0.5 s) can be hidden behind the boot screen's frame, which is what the
   person sees, without moving greetd before plymouth-quit (greetd must
   still follow the console font, which a VT that greetd opens would hang
   up, and plymouthd must have let go of DRM master before Hyprland asks
   for it). Done here: decisions 1 to 3.
3. **The 0.5 s look for the login screen on the screen.** Decision 4.
4. **Cheap cuts**: the greeter's caches (decision 5), and the desktop's
   helpers after its first frame (decision 6).

## Decision

1. **The display devices are held across Plymouth's exit.**
   `simurvan-splash-hold.service` (root, `bin/splash-hold`), wanted by
   greetd, ordered before `plymouth-quit.service`, `Type=notify`: it opens
   each DRM card (not a render node, not NVIDIA's) and says it is ready
   only then, so plymouth-quit runs after the devices are open. Opened
   while plymouthd is the DRM master, it never becomes one itself (the
   kernel gives a new opener master only when nobody holds it). It reads
   and writes nothing. Plymouth's exit is then not the last close: the
   frame it closed stays on the display. It lets go when it is stopped
   (`simurvan-login-watch` stops it, `--no-block`, as soon as a login is
   recorded, graphical or text; greetd's stop stops it, `PartOf=`) or
   after 30 s; it never fails a unit. Only while Plymouth answers
   (`ExecCondition=plymouth --ping`) and where frames are handed on at all
   (`ExecCondition=bin/leave-frame`: not on NVIDIA, not with
   `simurvan.handoff=off`); otherwise the boot is what it was.
2. **The greeter's Hyprland keeps that frame until the login screen has
   drawn.** Simurvan's Hyprland 0.57.2-2.4 adds `adopt-frame.patch` (with
   `simurvan-adopt-frame.hpp`). With `SIMURVAN_ADOPT_FRAME=NAMESPACE`:
   - the first buffer a display ever gets (the one its modeset needs) is
     filled with a copy of what that display shows now: the CRTC its
     connector drives, `GETFB2` (handles only to the DRM master, which
     Hyprland is), `MAP_DUMB` (Plymouth's buffers are dumb buffers), one
     linear plane of 32-bit RGB of the same size, made opaque. Anything
     else (another size, format or tiling, no handle, a buffer that does
     not map, a CRTC that is off) copies nothing and the background is
     painted as before. Each case is in the header and its unit test;
   - the renderer draws nothing, after the start event (which starts the
     login screen) and before anything else, until a layer of that
     namespace is mapped, or 5 s (an event-loop timer); then every display
     is damaged whole and drawn as upstream draws it. Unset, nothing of
     upstream changes.
   `bin/greeter` sets `SIMURVAN_ADOPT_FRAME=simurvan-greeter` exactly
   where it sets `SIMURVAN_LEAVE_FRAME` (bin/leave-frame says yes).
3. **The login screen starts whole.** `Greeter.qml` reads the same
   variable: with it, the face is at full opacity from its first frame
   (the bird where the boot screen drew it, and the field), so the screen
   goes from the boot screen's frame to the login screen in one frame.
   Without it, the fade over the night as before.
4. **"On the screen" when the login screen says it drew.** `bin/greeter`
   makes a pipe, `$run/wake`, held open for reading and writing (so a
   writer never blocks), and waits on it with `read -t`. `Greeter.qml`
   writes one line into it on its first swapped frame on the first screen
   (`[ -p "$1" ] && echo drawn 1<>"$1"`: only into a pipe, never a file).
   On that line bin/greeter asks Hyprland (the same `hyprctl` check as
   before) at once, then every 20 ms ten times; with no line it still
   asks every 0.5 s, so a login screen that never says so is still seen
   and the watchdog's bounds are unchanged. No fixed wait was added.
5. **The greeter's caches are kept from boot to boot** in
   `/var/lib/simurvan/greeter/cache` (its own directory, as GDM's
   `/var/lib/gdm` and SDDM's `/var/lib/sddm` keep theirs): Qt's compiled
   QML, Mesa's compiled shaders (64 MiB at most), fontconfig's. Emptied
   when the GPU changed (`cache-gpu`) or the last start drew nothing;
   Hyprland's old crash reports are removed at every start (the text login
   reads them for a display cause, ADR 0052). Where the directory cannot
   be written, the runtime directory as before. Security: only the
   greeter's processes read them; a greeter that was taken over could
   leave something for its own next start, never for root or the person,
   which is the same reach its records there already have.
6. **The desktop's helpers start after the desktop is on the screen.**
   `hypr/autostart.lua`: Quickshell and shell-watch at
   `hyprland.start`; mako, hyprsunset, hypridle, the polkit agent (which
   starts Qt and wakes the portals) and hardware-notice when the cover's
   layer closes, or after the cover's own limit (10 s) when no cover
   comes; at once outside a session greetd started; once (the third-party distro
   deferred its helpers the same way in two changes; nothing copied).
7. **Measured on CI, not assumed.** The ISO E2E Install job is run at
   least five times on this change and on its base, and compared runner
   CPU class by class with `study/loginbench/parse_boots.py`
   (`study/LOGIN-ADOPT.md`).

## Measured

See `study/LOGIN-ADOPT.md` (filled from the CI runs of this change; not
yet run when this was written).

## Consequences

- The bird stays on the screen from the boot screen to the login screen;
  the login screen's own start (about 1.5 s on the CI VM) is behind it.
- The time to the login screen's record no longer carries up to 0.5 s of
  the look; the login screen's second and later starts skip compiling.
- One more patched part of Hyprland to carry, small, each refusal falling
  back to the previous behaviour, offered upstream later.
- A held device delays nothing (it is opened before plymouth-quit, which
  runs after it is ready, at once).

## Risks

- A modeset to a copied frame on a driver whose dumb buffers do not map
  for a second opener: the copy is refused and the night is painted as
  before. A driver that lights the copied frame wrongly (format named
  XRGB but laid out otherwise) would show it wrongly for up to the hold:
  never seen on QEMU's GPUs, judged by the ISO E2E's frames.
- The hold's 5 s: a login screen that never maps (the ISO E2E's
  `greeter-draws-nothing`) shows the boot screen's frame for 5 s, then the
  night, then the watchdog's text login as before.
- The splash hold opens the cards while Plymouth is the master. If
  plymouthd ended between `plymouth --ping` and the open, the hold could
  become master and the login screen's Hyprland would not get it; it
  lasts until the login watch stops it, at most 30 s, after which the
  text login or a restarted greetd gets the display. Plymouth ends only
  through plymouth-quit, which is ordered after the hold.

## Not in this decision

- **The desktop's second cold start.** A login still starts the person's
  own Hyprland and Quickshell (1.7 to 3.2 s on the CI VM). Removing it
  without giving the greeter the person's desktop means starting the
  desktop before the password, locked: the person's compositor and shell
  up behind a lock screen from boot (ext-session-lock), the password
  unlocking it in one frame. Its cost is a design change of who runs
  before authentication; for Saman to decide, with full-disk encryption
  as its precondition.
- The session's half of `adopt` (the desktop's Hyprland keeping the
  greeter's last frame): blocked by logind's text-mode restore between the
  two sessions (ADR 0074, "the gap left"); a holder across that switch is
  the same mechanism as decision 1, but the console must also be unbound
  for it, which needs its own proof.
- Moving greetd before plymouth-quit (GDM's order): it saves the console
  font's 0.04 to 0.14 s and plymouth-quit's 0.06 to 0.13 s, and needs the
  console font off greetd's path first.
