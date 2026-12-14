# 0048. The handoff is proven by the screen before it is built: measured until every hop is, a check from then on

- Status: proposed
- Date: 2026-12-05

## Context

ADR 0041 (proposed) carries the boot screen's last frame through every
hop to the desktop: Plymouth closes instead of removing its framebuffer,
greetd leaves the VT in graphics mode, Hyprland adopts a lit display, and
the greeter's Hyprland leaves its last frame for the session's. Its
"Measured" section asks for the proof first: QEMU's screen every 0.1 s on
boot 1 of the install and dual-boot jobs, every screen from the boot
screen to the desktop the boot screen, the login screen or the desktop,
never the console's night or black.

Three things decide how that proof can land before the hops do:

1. **The pixels cannot tell the console from an empty compositor.** ADR
   0040 made the console's colour 0 the boot screen's night, rgb(10, 16,
   39), and Hyprland's background the same colour. A screen of the night
   with nothing on it is either; both mean that nobody handed the picture
   on. A console with text on it is told apart only by its glyphs: the
   text login samples at 99.86 % its background
   (`tests/fixtures/shots/text-login-night.png`), so it is a flat screen
   with a few light grey pixels, not a "dark" one.
2. **The test wrote on the console itself.** `iso-guest.sh`'s `say`
   printed every result on `/dev/tty1` too (for the screenshots). Plymouth
   holds tty1 in graphics mode, so that text waits in the VT's buffer and
   shows the moment the VT goes back to text mode: a console frame of the
   test's own, in exactly the span being judged.
3. **A strict check today would be red.** Nothing of ADR 0041 is built:
   the night shows between the boot screen and the login screen (ADR
   0040's look) and again between the password and the desktop (ADR 0041,
   context 3). The repository never lands a red check, and the hops will
   land one at a time.

The third-party distro (its boot-splash documentation) was studied for its
handoff: it replaced Plymouth with sway and Quickshell in the initramfs,
holds the DRM devices open across the stop, has greetd leave the VT in
graphics mode (`text_mode = false` in its greetd's `[terminal]`), and an
aquamarine that adopts a lit display (`AQ_SPLASH_ADOPT`) and holds it
until a named layer is opaque. Its own limits: from the login screen to
the desktop the console still shows, and no test proves any of it (its
issues report the gaps from people's screens). Nothing of it is copied
here: Simurvan keeps Plymouth (ADR 0041), names its own settings, and
starts from the proof.

## Decision

1. **The watch goes on to the desktop.** On boot 1 of the ISO E2E install
   job and of the dual-boot job, `qmp_shots.py` watches from the start
   through E2E-GREETER-READY (written into `handoff.tsv` as a mark), the
   password it types (the mark `typed`), to the guest's
   E2E-DESKTOP-SHOWN (both shell layers listed by the user's Hyprland)
   and 2 s after it; 180 s after the last mark at most, when the desktop
   never comes. ADR 0040's check judges only the screens up to
   E2E-GREETER-READY, exactly as before.
2. **Four kinds are frames nobody handed on**: `black` (as in ADR 0040),
   `night` (one flat screen of the night), `text` (one flat dark screen
   with the console's glyphs on it) and `blank` (one flat dark screen of
   another colour: an empty compositor, a greeter not risen). A screen is
   flat when 98 % of it is within 2 of its commonest colour.
   `check_handoff.py --held` judges two spans: from the first boot screen
   to the login screen, and from the password to the desktop. Held when
   neither has a frame of those kinds, both were watched to their end (the
   last screen the desktop), and no two screens in a span are more than
   0.75 s apart.
3. **Each hop is a fact the installed system carries, read by the guest**
   (`tests/e2e/handoff-lib.sh`, `e2e_handoff_hops`) and said on the
   serial console as `E2E-HANDOFF-HOPS retain=… closefb=… vt_graphics=…
   same_vt=… adopt=… leave=…`, before the password is asked:
   - `retain`: `plymouth-quit.service`'s effective ExecStart (drop-ins
     in systemd's order) is `plymouth quit --retain-splash`;
   - `closefb`: Plymouth's DRM renderer carries `CLOSEFB`;
   - `vt_graphics`: the configuration greetd.service runs with says
     `keep_graphics_mode = true` in `[terminal]`, and the greetd binary
     knows the key;
   - `same_vt`: greetd's VT is the one Plymouth held (tty1, or
     `plymouth.tty=`) and is the active VT once the login screen is up;
   - `adopt`: aquamarine knows `SIMURVAN_ADOPT_FRAME`, and the greeter
     and the session both set it;
   - `leave`: aquamarine carries `CLOSEFB` (the greeter's Hyprland leaves
     its last frame).
   These names are the contract ADR 0041's patches meet; a patch that
   names a setting differently changes its probe in the same pull
   request.
4. **Measured until every hop is built, a check from then on.** The
   runner's verdict (`e2e_handoff_verdict`) is `PASS` when the screen held
   the frame, `MEASURE` (the job stays green, the frames not held are
   named by kind and time) while the guest says any hop is missing, and
   `FAIL` only when every hop is built and a frame was still not held. So
   the hops land one by one without a red check, and the last one arms
   the strict judge by itself: a hop that is built but does not work on
   QEMU's GPUs cannot pass unseen.
5. **The test is silent on the console while it is watched.** On the
   canary chain's boot 1, `say` writes to the serial console and the log
   only, not to tty1, until E2E-DESKTOP-SHOWN.
6. **Every one of these expectations has a fast test** in CI's shell job:
   `tests/handoff_test.sh` (each probe on fake roots, the repository's own
   `system/` tree among them; the verdict; the wiring in both guests and
   both runners), `tests/qmp_shots_test.sh` (the watch through the marks
   to the desktop, against a stand-in QEMU monitor) and
   `tests/pixel_checks_test.sh` (the new kinds on real screens).

## Measured

ISO E2E run 47506580623 (branch `e2e/iso-47506580623`), install job, boot
1, `check_handoff.py --held` on its `handoff.tsv`: the guest said
`retain=no closefb=no vt_graphics=no same_vt=yes adopt=no leave=no`, so
`MEASURE`. Boot screen 3.85 to 8.41 s, `night` x19 8.55 to 10.86 s, the
login screen 11.27 s (widest gap 0.17 s); password typed 41.19 s, `black`
x1 41.61 s, `night` x9 41.78 to 43.24 s, the desktop 43.37 s
(`E2E-DESKTOP-SHOWN` 45.14 s; 41 screens, widest gap 0.43 s). As
expected, but for the one black frame after the password (the greeter's
Hyprland exiting; ADR 0049). The dual-boot job keeps no branch of its
own: its frames are not measured here yet.

## Consequences

- The watch runs about the login's length longer on boot 1 (screens
  every 0.1 s while the desktop starts), next to the login-to-shell time
  the speed summary reads.
- The results no longer show on the VM's screen during boot 1's handoff;
  the serial log and `guest-*.log` have them as before.
- ADR 0041's hops can be reviewed against a measurement each, and the
  last one turns the measurement into a gate without another change to
  the workflow.

## Not in this decision

- The hops themselves (ADR 0041 decisions 1 to 4): the next part.
- The GPU matrix ADR 0041 names (std, virtio-vga, virtio-gpu, qxl,
  vmware-svga, bochs): the `gpu` job does not watch its handoff yet.
- Evidence from inside the kernel (a trace of `KDSETMODE` on tty1): the
  guest's test starts too late in the boot to trace greetd's switch
  reliably; the screen is the proof, the hops are read from the system.
