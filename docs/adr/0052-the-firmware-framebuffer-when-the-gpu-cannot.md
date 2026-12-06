# 0052. The firmware's framebuffer from the next boot, when the GPU cannot give the login screen a picture

- Status: proposed (2026-12-06); release step R2 "safety net", part 2
- Date: 2026-12-06
- Builds on: [0050](0050-a-login-on-every-screen.md) (its "Not in this decision (R2's next part)": a later boot for a display left with no framebuffer, GPUs below GLES 3.0), [0029](0029-machine-state-converges.md) (state facts, `simurvan update --state-only`), [0036](0036-client-software-rendering-and-draw-watchdogs.md) (the greeter's watchdog), [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (early KMS), [0021](0021-limine-bootloader.md) (Limine entries)

## Context

ADR 0050 made sure a login comes up on tty1 whatever stops the login
screen. Two kinds of machine still end badly, and it left both for this
decision:

1. **A display left with no framebuffer.** A GPU driver that takes the
   firmware's framebuffer (the aperture hand-off that removes simpledrm)
   and then fails to drive the device (missing firmware, a device it
   refuses) leaves no DRM card and no fbdev framebuffer. Nothing can show
   a picture at that boot, not even ADR 0050's text login. QEMU's VMware
   SVGA is such a device: vmwgfx refuses it ("Hardware has no pitchlock",
   probe error -38; run 47524609759's `vmware-svga.png` is 100 % one
   colour while the text login runs). A person sees a black screen until
   they power the machine off, and the next boot is the same.
2. **A GPU whose GL is below OpenGL ES 3.0** (Intel GMA 900 to 4500 and
   Ironlake on Mesa's i915/crocus, Radeon R300 to R500 on r300, GeForce 6
   and 7 on nouveau's nv30). Hyprland's renderer needs a GLES 3.0 context:
   `src/render/OpenGL.cpp` of 0.57.2 tries 3.2, then 3.0, then
   `RASSERT(false, "EGL: failed to create a context with either GLES3.2 or
   3.0")`. The greeter then ends at the text login, at every boot.
3. **A GPU driver that binds late** (no early KMS for it, firmware loaded
   slowly): greetd can start before the DRM card exists. Hyprland
   (aquamarine) finds no GPU and ends; the login screen is lost for that
   boot although the display would have worked seconds later.

What both 1 and 2 can still have is the firmware's framebuffer (UEFI GOP),
which Linux drives with simpledrm when no GPU driver displaces it, and on
which Mesa draws with llvmpipe: a working login screen and desktop,
slower, without the driver's backlight control or outputs. ADR 0050's
`ramfb` case proves that path in the GPU matrix. The kernel has one switch
for exactly this: `nomodeset` ("DRM and fbdev drivers will not load if
they could possibly displace the pre-initialized output. Only the system
framebuffer will be available", the kernel's parameter documentation);
GPU drivers check it (`drm_firmware_drivers_only()`), simpledrm does not.

Two ways were weighed. *Predicting* (a table row per GPU family, ADR
0042) needs PCI id lists for four vendors' old families that cannot be
tested here, and a wrong row would put a working GPU on the CPU for good.
*Observing* uses the failure itself: only a machine whose login screen
already failed for a display reason gets the fallback, and the reason is
read from what the kernel (`/sys`) and Hyprland themselves say. Simurvan
observes; no GPU is ever put on the firmware's framebuffer ahead.

## Decision

1. **The cause of a failed login screen is named, from facts.**
   `login-fallback cause [LOG...]` says `no-display` when there is no DRM
   card and no fbdev framebuffer (`/sys/class/drm/card*`,
   `/sys/class/graphics/fb[0-9]*`; never `fbcon`, the console's own
   device, which is always there), `gles-below-3` when a log of Hyprland's
   holds its line above, and nothing otherwise. The greeter keeps
   Hyprland's output in `$XDG_RUNTIME_DIR/simurvan-greeter/hyprland.log`
   (as well as in the journal) and passes it, Hyprland's own log and crash
   report directories too (the greeter's `hyprland.lua` sets
   `debug:disable_logs = false` and `debug:enable_stdout_logs = true`:
   without both, Hyprland stops writing to its stdout once its config is
   read, before the GLES assertion); its text login records the cause
   (`/run/simurvan/login/state`, key `cause`). Simurvan's own text login
   (`login-fallback issue`) names `no-display` the same way.
2. **A late GPU driver is waited for.** When there is no DRM card, the
   greeter waits up to 15 s (`SIMURVAN_GREETER_CARD_WAIT`) for one before
   it starts Hyprland, and says so in the journal; with none, it gives the
   text login ("no display device (no DRM card) after 15 s"). The watch's
   90 s deadline (ADR 0050) still holds the card wait, the greeter's 20 s
   watchdog, its 10 s stop and a retry (a test keeps them together).
3. **The fallback is asked for once a boot, by root.** The login watch,
   when the record it reads is a text login with a cause, and the text
   login service, when its cause is `no-display`, start
   `simurvan-display-fallback.service` (`--no-block`, at most once a boot:
   `/run/simurvan/login/display-asked`). It runs `login-fallback display`:
   for `no-display` it first gives a late driver 15 s more
   (`SIMURVAN_DISPLAY_SETTLE`): a display that appears is never kept off.
4. **`simurvan machine display-fallback --cause CAUSE`** refuses what the
   fallback cannot mend: a boot already on `nomodeset`; `no-display` with a
   DRM card or a framebuffer there, or with no PCI display controller at
   all; `gles-below-3` with no card, or only the firmware's framebuffer
   already; a machine not booted by Limine (it says to add `nomodeset`
   by hand). Otherwise it writes `/var/lib/simurvan/display-fallback`
   (`want fallback`, the cause, the GPU, when) and runs `simurvan update
   --yes --state-only`. An update already running holds the lock: the
   script tries three times, 20 s apart; a refusal is not retried.
5. **A new state fact, `display`** (ADR 0029): while the record wants the
   fallback, every Limine entry has `nomodeset`, added with the update's
   snapshot pair, kept config and undo; the record notes that Simurvan put
   it there only when no entry had it before (an admin's own `nomodeset`
   is never taken out). `simurvan state` and doctor's `state` show it
   (`reboot` until the next boot).
6. **No picture at all: the machine restarts into it.** For `no-display`,
   once the fallback is on the next boot's entries (`simurvan state` says
   `display reboot`), with still no picture and nobody logged in (a
   session of class `user`, over the network too), `login-fallback display`
   says so in the journal and runs `systemctl reboot`. Nothing could be
   shown at that boot, and the person would otherwise power the machine
   off at a black screen. It cannot loop: a boot on `nomodeset` refuses
   the fallback (4). For `gles-below-3` the text login is on the screen
   and says what the next start does; nothing restarts.
7. **The text login says what happens next**, under ADR 0050's note
   (`login-fallback note REASON CAUSE`, every line within 80 columns): for
   `gles-below-3` "This GPU cannot draw the desktop: it has no OpenGL ES
   3.0. From the next start the screen's basic mode is used, drawn by the
   CPU: restart for it.", for `no-display` the same about the driver
   leaving no picture.
8. **Doctor warns, and the way back is one command.** `graphics` warns
   while the record wants the fallback: "the GPU's driver is kept off the
   display (nomodeset): CAUSE when the login screen failed (GPU: …); the
   firmware's framebuffer shows the desktop, drawn by the CPU", with the
   hint `sudo simurvan machine display-retry`, which sets `want driver`
   and runs the update: `nomodeset` comes out of every entry (only when
   Simurvan put it there) and the record goes. Should the driver fail
   again, steps 1 to 6 bring the fallback back by themselves. There is no
   automatic retry after a kernel update: a driver known not to work would
   cost a failed login screen after every kernel.
9. **Proven in the ISO E2E `gpu` job.** `vmware` grows to three boots:
   boot 1 on QEMU's VMware SVGA (no picture) holds the cause, the record,
   `nomodeset` on every entry and `display reboot`, then lets the machine
   restart itself (a test-only `/etc/simurvan/e2e/hold-reboot` holds the
   restart until the checks are done; boot 2 reads the restart's journal
   line from boot 1); boot 2 on the same device with `nomodeset`: vmwgfx
   stays off, simpledrm, `machine.txt` says software, the greeter draws
   (judged by its pixels), doctor warns, no new fallback is asked, then
   `display-retry` takes it out; boot 3 is ADR 0036's software-set boot on
   the standard VGA, now also without `nomodeset`. A new `gles2` case: a
   test-only `/etc/simurvan/e2e/gles2-only` gives the greeter's Hyprland
   Mesa's `MESA_GLES_VERSION_OVERRIDE=2.0` (never on the firmware's
   framebuffer); Mesa sets the context's version from the override before
   it checks the requested one (`_mesa_initialize_context` →
   `_mesa_override_gl_version`, then `st_api_create_context` refuses
   `ctx->Version < 30` with `ST_CONTEXT_ERROR_BAD_VERSION`; Mesa main,
   read 2026-12-06), so EGL refuses Hyprland's 3.x contexts as a GLES 2
   driver does. Boot 1: Hyprland's line in the journal, the greeter's
   text login (judged), the cause, `nomodeset`, no restart; boot 2: the
   greeter, the login and the desktop on simpledrm (judged), llvmpipe,
   doctor. The install job holds that a display that works never gets a
   fallback (no record, the unit never ran, no `nomodeset`).

## What is tested, and what is not

- Rust: the `display` fact (added to every entry, `added` only when none
  had it, `reboot` until the boot, twice changes nothing, the retry takes
  it out and keeps the rest, an admin's `nomodeset` never taken out);
  `display_refusal` on a fake `/sys` (VMware SVGA with no driver, a
  framebuffer, no display controller, GMA-like `i915`, simpledrm only);
  doctor's warning and hint; the record's format.
- Shell: `tests/login_fallback_test.sh` (the causes, the notes' widths,
  the record, the watch asking once, the text login service, the unit's
  restart and when it does not restart, the E2E hold, a late display, the
  retries); `tests/greeter_test.sh` (Hyprland's GLES line kept and named,
  no display device after the card wait, a late card, the E2E switch only
  off the firmware's framebuffer).
- ISO E2E (above): VM only; not run in this sandbox (no KVM).
- **Not provable in a VM, and not claimed:** a real GMA/R300/GeForce 7
  (the override stands in for the driver; the driver of the VM's display
  is bochs-drm, which Mesa drives with llvmpipe either way); a real GPU
  whose driver fails after the hand-off (missing firmware): QEMU's VMware
  SVGA stands in, and it is the one such device QEMU has; a real late
  driver (the greeter's wait is tested with stand-ins only); `nomodeset`
  on a hybrid laptop keeps every GPU driver off, the working one too
  (read, not run: the firmware's framebuffer is the one the firmware
  chose, so there is still a picture); a machine with no GOP framebuffer
  at all (legacy BIOS VGA text mode is not an install target, ADR 0021).

## Consequences

- A machine whose GPU leaves no picture shows a working login screen
  about a minute after power-on (one restart), instead of a black screen
  for good; one whose GPU has no OpenGL ES 3.0 shows a text login that
  says to restart, then the desktop from the next start.
- Those machines draw on the CPU at the firmware's resolution, with no
  brightness keys from the GPU driver and no second output, until the
  person runs `display-retry`; doctor says so every time.
- A boot whose login screen failed for one of these causes changes the
  boot entries (inside a snapshot pair, undoable like any update).
- One more unit, one more state fact and record, and a 15 s wait only on
  a machine with no DRM card at greetd's start.

## Measured

Probe runs on branch `probe/r2b` (QEMU on GitHub's x86_64 runners, OVMF,
Mesa 26.3.1, Hyprland 0.57.2):

- ISO E2E 47585379790 (only=all, f8d662f9): install, live, dual boot and
  the systemd-boot move green; `gpu` red for two faults of this change,
  fixed before the pull request: `class/graphics/fb*` also matched
  `fbcon`, the console's own device that is always there, so a machine
  with no picture was taken for one with a framebuffer (vmware: "no
  restart within 120 s"); and the greeter's Hyprland stopped logging once
  its config was read, so its GLES assertion never reached the log
  (gles2: "Hyprland exited with 134", no cause). Decision 1 now counts
  `fb[0-9]*` only, and the greeter's `hyprland.lua` keeps Hyprland's
  stdout log on.
- ISO E2E 47589608268 (only=gpu, b30f79ca): every case green.
  - `vmware`: boot 1 (44 s) on QEMU's VMware SVGA: no DRM card, cause
    `no-display`, `nomodeset` on every entry, the machine restarted
    itself; boot 2 (23 s): `nomodeset`, vmwgfx stayed off, simpledrm on
    OVMF's GOP framebuffer (so QEMU's VMware SVGA does give the firmware's
    framebuffer under `nomodeset`), the greeter on the screen 2 s after
    Hyprland started and judged by its pixels, doctor warned,
    `display-retry` took `nomodeset` out; boot 3 (30 s) the software-set
    boot on the standard VGA. 100 s for the three boots.
  - `gles2`: boot 1 (18 s): Hyprland's own line "EGL: failed to create a
    context with either GLES3.2 or 3.0", cause `gles-below-3`, text login,
    `nomodeset`, no restart (a picture was there); boot 2 (24 s):
    simpledrm, llvmpipe (LLVM 23.1.5, OpenGL ES 3.2), the greeter, the
    password logs in and the desktop is drawn. 44 s.
