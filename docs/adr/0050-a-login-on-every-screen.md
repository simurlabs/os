# 0050. A login on every screen: software drawing said ahead, and a text login when the login screen cannot come up

- Status: proposed (2026-12-05); release step R2 "safety net", part 1
- Date: 2026-12-05
- Builds on: [0036](0036-client-software-rendering-and-draw-watchdogs.md) (clients in software, the two watchdogs), [0042](0042-the-machine-says-what-it-needs.md) and [0046](0046-every-boot-looks-again.md) (the machine is read again at every boot), [0041](0041-the-boot-screen-hands-its-frame-on.md), [0048](0048-the-handoff-proven-before-it-is-built.md) and [0049](0049-the-handoffs-first-hops.md) (the boot screen's frame, tty1 kept in graphics mode)

## Context

Saman (2026-12-05): computers should be beautiful for everyone when they
start; on any machine, old or new, the boot reaches a beautiful login or
desktop, never a black screen or a hang. Release step R2 asks for three
things: a software-rendering path for displays with no usable GL, a
watchdog that ends at a readable text login, and a GPU matrix in CI that
proves either the desktop or the fallback draws.

### What was already there

- ADR 0036: on vmwgfx the clients draw in software (`client.env`); the
  login screen's watchdog gives the text login (`agreety`) after 20 s
  without its layer, retries once in software and keeps that per GPU; the
  shell's watchdog restarts the shell in software.
- The ISO E2E `gpu` job: QEMU's `std`, `virtio-vga`, `virtio-gpu-pci`,
  `qxl-vga` and `bochs-display` draw the login screen and the desktop
  (pixels judged); a `watchdog` case and a `vmware` case.

### What the sources and the runs say (Hyprland 0.57.2, aquamarine, Mesa 26.3 of snapshot 2026/11/29)

1. **No variable makes Hyprland draw in software, and none is needed.**
   Hyprland's renderer is OpenGL ES only: `CHyprOpenGLImpl` opens an EGL
   display on the DRM device (`EGL_PLATFORM_DEVICE_EXT`, else GBM) and
   asserts a GLES 3.2 or 3.0 context (`src/render/OpenGL.cpp`). The
   variables it reads are `HYPRLAND_*` (trace, systemd, crash reporter,
   `HYPRLAND_EGL_NO_MODIFIERS`); aquamarine reads `AQ_DRM_DEVICES`,
   `AQ_NO_ATOMIC`, `AQ_NO_MODIFIERS`, `AQ_MGPU_NO_EXPLICIT`,
   `AQ_FORCE_LINEAR_BLIT`, `AQ_NO_KMS_REQUIREMENT`, `AQ_TRACE`
   (`src/utils/Shared.cpp` and its callers, aquamarine main of
   2026-12-03). There is no `WLR_RENDERER`: that is wlroots'.
   - `LIBGL_ALWAYS_SOFTWARE=1` given to Hyprland: Mesa's EGL device
     platform then takes the software device with no DRM fd at all
     ("Not allowed to force software rendering when API explicitly
     selects a hardware device", Mesa's `src/egl/drivers/dri2/platform_device.c`
     on main, read 2026-12-05), so buffers cannot
     be shared with the display: ADR 0036's "no renderer left", now
     traced to the line. `MESA_LOADER_DRIVER_OVERRIDE=kms_swrast` fixes
     the compositor but breaks clients, which get the render node, where
     dumb buffers are refused (a report on UTM with Hyprland 0.56.1,
     https://github.com/ya-luotao/msb-omarchy/blob/main/docs/assessment.md).
   - Where Mesa has no 3D driver for the card, it falls back to
     `kms_swrast` (llvmpipe on the primary node) by itself, for Hyprland
     and its clients alike. Every display of the GPU matrix does that
     today: the job's `RENDERER` lines say llvmpipe on `bochs-drm`,
     `virtio-pci`, `qxl` (run 47524609759). Hyprland 0.57.2 detects a
     software renderer from `GL_RENDERER` (llvmpipe, softpipe) and takes
     its synchronous path there (Hyprland #16343, in 0.57.2).
   So the software path is a fact of the card's driver, decided by Mesa,
   not a choice to make with variables. What can be done is to say it
   ahead, correctly, and hold that to what Mesa did.
2. **The firmware's framebuffer is the path for a GPU with no driver.**
   A GPU no driver takes, a driver that is kept off (`nomodeset`), or a
   machine with no GPU at all leaves the firmware's framebuffer, which
   Linux drives with simpledrm (`simple-framebuffer`). Hyprland runs there
   on llvmpipe (https://bbs.archlinux.org/viewtopic.php?id=313336,
   2026-04: aquamarine "with driver simpledrm", "Renderer: llvmpipe").
   One report says otherwise for the same versions (Omarchy #21182: a
   session hung on simpledrm on an Apple M3 Pro); the `ramfb` case below
   is what shows it here. The matrix had no such case.
3. **doctor said "drawn with the GPU" on every one of those cards**, which
   is not what happens.
4. **A login screen that never comes up was nobody's to catch.** The
   greeter's watchdog lives in the greeter: when greetd itself cannot
   start (Arch's unit restarts it and gives up after 5 starts in 30 s,
   `Restart=always`, `StartLimitBurst=5`), or the greeter or its
   compositor hangs before the watchdog can act (a compositor stuck in
   the kernel outlives SIGKILL, and the greeter then `wait`ed for it with
   no bound), tty1 stays as the boot screen left it. Since ADR 0049 that
   is graphics mode, in which the console draws nothing: a frozen boot
   screen or the night, for good.
5. **The text login did not say what to do.** Run 47524609759's
   `text-login.png`: the greeter's developer lines ("simurvan: the
   graphical login drew nothing (GPU: …)"), then agreety's `/etc/issue`,
   which it expands only in part (Arch's `\S{PRETTY_NAME}` shows as
   "Arch Linux{PRETTY_NAME}"), then the prompt. Nothing on how to report
   it.
6. **`start-hyprland` does not loop on a Hyprland that cannot start.** It
   restarts (in safe mode) only a Hyprland that crashed after it
   initialized: `run()` returns "clean" when `!m_hyprlandInitialized`
   (`start/src/core/Instance.cpp`). A session whose compositor cannot
   start ends, and greetd returns to the login. Nothing to add there.
7. **QEMU's VMware SVGA leaves no framebuffer at all.** vmwgfx takes the
   firmware's framebuffer, then refuses the device (no pitchlock): the
   `vmware` case's boot 1 screen is the night, 100 % one colour, though
   the text login runs (run 47524609759, `vmware-svga.png`, described,
   not judged). No text can show on that boot; only a later boot can do
   better (below, not in this decision).

Omarchy (basecamp/omarchy) was read for this only to learn: it has no
fallback of this kind (its `omarchy-hw-software-rendering` asks Mesa,
after the fact, whether the session is on llvmpipe). Nothing is copied.

## Decision

1. **How each card draws is said ahead, from its driver** (ADR 0042's
   way: the machine read from `/sys`, as data, tested).
   `simurvan machine detect` writes a `render` line per card into
   `/etc/simurvan/machine.txt`: `software` for a driver Mesa has no 3D
   driver for (`NO_3D` in `crates/simurvan-cli/src/machine.rs`: `ast`,
   `bochs-drm`, `cirrus`, `cirrus-qemu`, `gud`, `hyperv_drm`, `mgag200`,
   `qxl`, `simple-framebuffer`, `udl`, `vboxvideo`) and for a virtio GPU
   without virgl (bit 0 of its `features`, `VIRTIO_GPU_F_VIRGL`, on the
   virtio device under the card's PCI function, or on the card's own
   virtio-mmio device); `gpu` otherwise, never claimed wrongly as
   software. It changes nothing Mesa does: it is what doctor reads and
   what the E2E holds to Mesa's renderer.
2. **doctor says it.** `graphics` passes with "drawn in software by the
   CPU: bochs-drm has no 3D (Mesa's llvmpipe)" when every card draws in
   software, "drawn with the GPU" otherwise and for a `machine.txt` from
   before this decision.
3. **The login is recorded for each boot.** `bin/greeter` records
   `graphical` once its layer is on the screen and `text` with the reason
   before its text login (`/usr/share/simurvan/bin/login-fallback record`,
   `/run/simurvan/login/state`, `key<TAB>value` lines with the GPU; the
   directory made by greetd's drop-in for the user `greeter`). doctor
   warns on `text` with the reason and where to report it.
4. **A deadline outside the greeter.** greetd's drop-in wants
   `simurvan-login-watch.service` (`Type=exec`, after greetd, never
   holding up the boot): when no login is recorded within 90 s of greetd's
   start, greetd still runs and nobody is logged in (a session of class
   `user`), it says so in the journal (`simurvan-login`) and starts
   `simurvan-text-login.service`. 90 s is the greeter's 20 s watchdog,
   its 10 s to stop a Hyprland and a retry, with room for a slow first
   start on an old CPU; a test holds the two together.
5. **greetd failing is the same ending.** greetd's drop-in sets
   `OnFailure=simurvan-text-login.service`: Arch's own start limit (five
   starts in 30 s) decides when greetd has failed; nothing is retried
   further.
6. **Simurvan's text login.** `simurvan-text-login.service` is a getty of
   Simurvan's own on tty1: it conflicts with greetd (stops a hung one) and
   `getty@tty1`, sets tty1 back to text mode (`TTYReset=`: systemd's
   `terminal_reset_ioctl`, `KDSETMODE KD_TEXT`; ADR 0049 leaves tty1 in
   graphics mode), and runs agetty with an issue file written by
   `login-fallback issue`. The next boot tries the login screen again.
7. **Every text login says why and how to report it, on a clean screen.**
   `login-fallback note REASON`, used by both text logins: what happened
   and that the files are safe, `Why: REASON (GPU: …)`, and one line,
   `Report it: log in, run simurvan doctor, send to
   github.com/simurlabs/os/issues` (doctor's address too); every line but
   the reason within 80 columns, no backslash for agetty to expand. The
   greeter's text login clears the console, prints it, and sends agreety's
   stdout, which carries only `/etc/issue`, to `/dev/null` (its prompts
   are on stderr); should the note fail, agreety keeps its own issue.
8. **The greeter never waits without a bound.** After SIGKILL it waits at
   most 5 s for Hyprland, then gives the text login all the same and says
   that Hyprland did not stop.
9. **The GPU matrix grows, and is held to what it said.** The ISO E2E
   `gpu` job gains `ramfb` (no GPU: OVMF's framebuffer through QEMU's
   ramfb, simpledrm) in the matrix, and `login-fallback`: boot 1 with
   greetd's binary moved away (systemd's `start-limit-hit`, the text
   login, its screen judged by its pixels, doctor), boot 2 with a greeter
   that hangs (test-only file `/etc/simurvan/e2e/greeter-hangs`; the
   watch's deadline set to 30 s by a drop-in; the text login 30 to 45 s
   after greetd, greetd stopped, the screen judged). Every matrix case
   checks that `machine.txt` said `software` and Mesa's renderer is
   llvmpipe, and doctor's new wording; the install job checks the login
   recorded `graphical` and no text login.

## What is tested, and what is not

- Rust: the `render` line for every QEMU display, virtio with and without
  virgl (PCI and mmio), the GPUs with 3D drivers and vmwgfx
  (`how_each_card_draws_is_said_ahead`); doctor's wording from
  `machine.txt` and the text-login warning with the report address.
- Shell: `tests/login_fallback_test.sh` (new, CI shell job): the note's
  text and widths, the record, the watch (on time, after the deadline,
  greetd gone, a person logged in, only the greeter's session), the
  issue's reasons, the units' lines that make it work and the deadline
  held to the greeter's own; `tests/greeter_test.sh`: the record, the
  clean screen, agreety's issue line gone, the hang switch;
  `tests/client_env_test.sh`: the firmware framebuffer's GPU line;
  `tests/hardware_later_test.sh`: the new units read as units.
- ISO E2E (VM only, above). Not run here: no KVM in this sandbox.
- Not covered: a real GPU whose GL is below GLES 3.0 (below), real
  VMware, a compositor stuck in the kernel (no VM reproduces it; the
  bound in point 8 is read, not run).

## Not in this decision (R2's next part)

- **A later boot for a display left with no framebuffer** (point 7 of the
  context, and the real case behind it: a GPU driver that takes the
  firmware's framebuffer and then fails, such as missing firmware). The
  boot check (ADR 0046) could see a display device whose driver failed and
  no DRM card, and keep that driver off the display at the next boot
  (simpledrm then draws, as `ramfb` proves). It changes the kernel's
  command line, so it is its own decision.
- **GPUs whose GL is below GLES 3.0** (Intel GMA 900 to 4500, Radeon
  R300 to R500, GeForce 6 and 7): Hyprland cannot start there, so today
  they end at the text login after 20 s. Keeping their driver off the
  display (their own `modeset=0`) would give them the firmware's
  framebuffer and llvmpipe: a desktop, slower, without the driver's
  backlight control. A table row per family (ADR 0042), for Saman to
  decide.
- **Legacy BIOS.** The installed system is UEFI only (ADR 0021: BIOS is
  not an install target), so the matrix is UEFI; the live ISO on BIOS is
  not in it.
- **The handoff on every display.** The `gpu` job does not yet watch the
  frames between the boot screen and the login screen (ADR 0048, 0049).

## Consequences

- No machine stays at a frozen boot screen or a black one while its
  display works: within 90 s of greetd (20 s when the greeter's own
  watchdog acts) tty1 has a login that says why and how to report it,
  and doctor says the same after the login.
- doctor no longer says "drawn with the GPU" where the CPU draws.
- A greeter that takes longer than 90 s to come up is replaced by the
  text login for that boot, though it might have come up later. The
  greeter itself gives up at 20 s, so only a hang reaches the deadline.
- Two more units and one more script to keep; the text login's text is in
  one place (`login-fallback note`).
