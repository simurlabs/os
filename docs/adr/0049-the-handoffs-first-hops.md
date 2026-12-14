# 0049. The handoff's first hops: Plymouth leaves its frame, greetd keeps graphics mode

- Status: proposed (2026-12-05); ADR 0041 part 2, its hops `retain`, `closefb` and `vt_graphics` built; `adopt` and `leave` are the next part
- Date: 2026-12-05

## Context

ADR 0041 carries the boot screen's last frame to the desktop in four
hops; ADR 0048 put the proof in place first, as a measurement that turns
into a check once the guest says every hop is built. This is the first
part of the hops. It departs from ADR 0041 where the sources and the
measurement say something ADR 0041 did not know, so it is a decision of
its own.

### What the screen shows today

ISO E2E run 47506580623 (the first with ADR 0048; kept on the branch
`e2e/iso-47506580623`, `handoff.tsv` and `boot1.log`), install job, boot 1,
QEMU's screen every 0.1 s (seconds since QEMU started):

- The guest said `E2E-HANDOFF-HOPS retain=no closefb=no vt_graphics=no
  same_vt=yes adopt=no leave=no`.
- Boot screen to login screen: the boot screen 3.85 to 8.41 s, then 19
  `night` screens 8.55 to 10.86 s (the console's night with nothing on
  it), `dark` 10.98 s and `other` 11.13 s (the login screen rising), the
  login screen 11.27 s; widest gap 0.17 s. In the journal (kernel time,
  about 1.4 s behind QEMU's): `plymouth-quit.service` 6.97 to 7.11 s,
  greetd 7.25 s, the greeter's session 7.28 s.
- Password to desktop: typed 41.19 s, one `black` screen 41.61 s, 9
  `night` screens 41.78 to 43.24 s, the desktop 43.37 s
  (`E2E-DESKTOP-SHOWN` 45.14 s); 41 screens, widest gap 0.43 s. In the
  journal: the greeter's session closed 40.27 s, the user's opened 40.27 s.

So the night shows for 2.3 s before the login screen and 1.5 s before the
desktop, and the frame after the password starts with one black screen:
the greeter's Hyprland exits, the kernel removes its framebuffer (the
screen goes off), then gives the display back to its console. The
dual-boot job pushes no branch of its own; its frames are not in this
measurement.

### What the sources say (the versions of snapshot 2026/11/29)

1. **Plymouth 26.134.222 does not remove its framebuffer on quit; the
   kernel does.** ADR 0041 read `ply_renderer_buffer_free` → `drmModeRmFB`;
   that path runs only when a renderer is closed. On `quit`, plymouthd frees
   its device manager without closing the renderers ("in this case we don't
   deactivate / close for retain-splash purposes",
   `ply-device-manager.c`, `free_devices_from_device_path (..., false)`)
   and exits. Linux then releases every framebuffer the process added
   (`drm_fb_release`), and one still on the screen is removed with RMFB's
   meaning: its planes and CRTCs are turned off. `--retain-splash` only
   leaves the VT in graphics mode (`quit_splash` skips
   `ply_terminal_deactivate_vt`). `DRM_IOCTL_MODE_CLOSEFB` (Linux 6.8)
   takes a framebuffer out of the process's list without turning anything
   off, so the release at exit leaves it alone.
2. **A closed frame survives only while someone else holds the DRM
   device.** When the last file of a DRM device is closed, Linux gives
   the display back to its framebuffer console (`drm_lastclose` →
   `drm_client_dev_restore`, `drivers/gpu/drm/drm_file.c`), in graphics
   mode or not. ADR 0040's runs saw exactly this (decision 6: the
   console's unpainted buffer, then the night, the moment Plymouth let
   go). With `plymouth-quit.service` before greetd, as today, nobody holds
   the device when plymouthd exits: its closed frame is replaced by the
   console's night all the same. The frame reaches the login screen only
   once Plymouth quits after the greeter's compositor has opened the
   device: the units' order changes, with ADR 0041's third hop (Hyprland
   takes the lit display over instead of modesetting it).
3. **greetd 0.10.3 sets text mode before every session**
   (`session/worker.rs`: `KDSETMODE KD_TEXT`, "for compatibility"), and
   has no setting for it; neither has its upstream `main`
   (0.10.3-29-g9cba565, read 2026-12-05). Its configuration parser ignores
   keys it does not know, so a greetd without the patch reads Simurvan's
   configuration as before.
4. **After the password, logind puts the VT back in text mode, not
   greetd.** When the greeter's Hyprland, the session's controller,
   lets go, logind restores the VT (`session_restore_vt`: text mode, the
   keyboard, `VT_AUTO`) before greetd starts the person's session. So
   ADR 0041's decision 4 (the greeter's Hyprland closes its last frame,
   the session's adopts it) also needs the VT kept in graphics mode
   across the greeter session's end; greetd's setting does not reach it.
   The same restore is what puts a text login back in text mode.

The third-party distro was read again for this, only to learn: it
replaces Plymouth, so none of its unit order applies; nothing of it is
copied.

## Decision

1. **Plymouth quits retaining its splash.** A drop-in,
   `plymouth-quit.service.d/simurvan-retain.conf`, sets `ExecStart=-/usr/bin/plymouth
   quit --retain-splash`. ADR 0040's `console-night` still runs first:
   the night is what shows whenever the frame is not taken over.
2. **Simurvan's Plymouth closes, not removes, its last frame**
   (`packaging/plymouth`, ADR 0041 decision 1, as point 1 above finds it):
   Arch's recipe at the snapshot's tag, exactly (source, cherry-pick,
   edits, helper files read from Arch's repository with their checksums),
   and one patch. On `quit --retain-splash` only, just before the device
   manager is freed, each renderer gets an optional `retain_scan_out()`;
   the DRM renderer closes the framebuffer each head shows with
   `DRM_IOCTL_MODE_CLOSEFB`, also when deactivated (the next DRM master may
   already show it). A kernel without CLOSEFB (`EINVAL`/`ENOTTY`), a quit
   without `--retain-splash`, the other renderers, or `plymouth.rmfb` on
   the kernel command line: Plymouth as upstream, the kernel removes the
   frame. It traces `[simurvan] CLOSEFB` (the probe's string).
3. **Simurvan's greetd keeps graphics mode** (`packaging/greetd`, ADR
   0041 decision 2): Arch's recipe, its own build of the `greetd` binary
   only (Arch's `greetd-agreety` stays the text login, over greetd's
   socket), and one patch: `keep_graphics_mode = true` in `[terminal]`
   skips the worker's text mode; unset or false it is upstream's. When
   greetd cannot start the greeter at all it still resets the VT to text
   mode (`reset_vt`), so its error shows. Simurvan's
   `greetd.toml` sets it.
4. **The text login sets text mode itself.** `bin/greeter`'s fallback
   (`text_login`) first takes control of its own logind session and lets
   go as `busctl` ends (`TakeControl`), which makes logind restore the VT
   (point 4); then `agreety`. When the greeter's Hyprland held the session,
   logind has done it already; on a VT in text mode nothing changes; it is
   never fatal. The emergency shell and the gettys reset their VT as they
   always did (`plymouth quit` without `--retain-splash`, `TTYReset=`).
5. **Built and shipped as Simurvan's Hyprland is** (ADR 0038):
   `build-packages.sh --plymouth --greetd`; the Packages workflow builds
   each only when its version is not published; the ISO takes the
   published file or builds it (the ISO E2E caches it); the system image
   and the installer's step 9 install them over the snapshot's and check
   them (`pacman -Qkk`; the live system keeps Arch's Plymouth, whose data
   files are byte for byte Simurvan's, so the image shares them with it
   and the install gives each copy its package's time, ADR 0027); `move-snapshot.sh` follows Arch's rebuilds
   (`26.134.222-3.1`, `0.10.3-2.1`: Arch's pkgrel and one number) and
   stops at a new version, for the patch to be checked against it. x86_64
   only: aarch64 keeps Arch Linux ARM's (the drop-in and the key apply
   there with upstream's behaviour).
6. **The probes keep their names** (ADR 0048 decision 3): the installed
   system now says `retain=yes closefb=yes vt_graphics=yes same_vt=yes
   adopt=no leave=no`, so the verdict stays `MEASURE` and the gate stays
   off, by design.

### The next part (not built here)

- **The order** (point 2): Plymouth gives up the display without letting
  go of the device (`plymouth deactivate`) before the greeter's Hyprland
  starts, and quits retaining its splash once that Hyprland has the
  device; the text login and a greeter that never starts must still get
  the console. ADR 0040 set a deactivated Plymouth aside because greetd's
  text mode showed the console all the same; with decision 3 that reason
  is gone.
- **`adopt`** (ADR 0041 decision 3): Simurvan's aquamarine
  (`SIMURVAN_ADOPT_FRAME`), set by the greeter and the session.
- **`leave`** (ADR 0041 decision 4): aquamarine closes its last frame
  with CLOSEFB as the greeter's Hyprland exits, and the VT stays in
  graphics mode across the greeter session's end (point 4), or the
  session's compositor never sees the frame.
- None of these can be shown safe without a VM run: they change who holds
  the display at each step and what happens when a step fails.

## Measured (to fill in)

The first ISO E2E run with this decision, install job, boot 1: the guest
says `retain=yes closefb=yes vt_graphics=yes`, a `MEASURE` line, every job
green. Expected on the screen: the night still between the boot screen and
the login screen (point 2: nobody holds the device when plymouthd exits)
and after the password (point 4), and no `text` frame between the boot
screen and the login screen (tty1 now stays in graphics mode).
`plymouth.debug` on the command line would show the
`[simurvan] CLOSEFB` line in `/var/log/plymouth-debug.log`.

## Consequences

- Two more packages Simurvan builds and carries (the third, aquamarine,
  comes with the next part), each with a fallback to upstream behaviour
  and each to be offered upstream (GPL-2.0-or-later, GPL-3.0-only, as the
  projects).
- tty1 stays in graphics mode after the boot screen. Text written there
  before the greeter's Hyprland starts (a kernel message with `quiet` off)
  waits in the VT instead of showing. A greeter greetd cannot start at
  all still gets tty1 in text mode (`reset_vt`), and the text login sets
  it itself (decision 4).
- A framebuffer console that is not 32 bits per pixel is not painted the
  night by `console-night` (ADR 0040 decision 6), and in graphics mode the
  console no longer paints it either: such a machine may show one black
  frame where it showed the night.
- `tests/handoff_patches_test.sh` (CI, arch job) checks both patches
  against the exact sources and runs greetd's tests on the patched
  source; `tests/handoff_test.sh` the probes on Simurvan's builds;
  `tests/greeter_test.sh` the text login's text mode; the PKGBUILDs'
  `check()` the probe's strings in the built files; `iso-guest.sh` the
  installed builds and the renderer in the initramfs.

## Not in this decision

- The hops `adopt` and `leave`, and the order (above).
- The GPU matrix ADR 0041 names: the `gpu` job does not watch its
  handoff yet (ADR 0048).
