# ADR 0242: What the GPU asks of the desktop

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0036 (clients in software on vmwgfx; Hyprland draws the cursor there), ADR 0050 (cards Mesa has no 3D driver for), ADR 0241 (Simurvan's own motion)
- Changes: a new `hypr/gpu.lua`, read by the desktop (`hypr/simurvan.lua`) and the login screen (`greeter/hyprland.lua`)

## Context

Saman (2026-12-19), on a VMware VM: the pointer and the whole system lag.
`simurvan doctor` there said the desktop is drawn with the GPU and the
apps in software (`/etc/simurvan/client.env`).

Two things were left to files written once by `simurvan machine detect`:

- Hyprland drawing the cursor itself on vmwgfx (`/etc/simurvan/env.lua`,
  ADR 0036). A machine layer removed, or kept as the person's own from
  before, lost it; the login screen read it too, by the same file.
- Nothing turned the desktop's effects down where Hyprland draws on the
  CPU (Mesa's llvmpipe: qxl, bochs, the firmware's framebuffer, a virtio
  GPU without virgl). There, blur, shadows and every animation are paid
  for in every frame by the CPU.

## Decision

1. **`hypr/gpu.lua`** reads each DRM card's `device/uevent` (driver and
   PCI id) when the config is read; it writes nothing.
2. **The cursor.** On vmwgfx (or PCI 15ad:0405) and VirtualBox's
   vboxvideo, Hyprland draws the cursor (`cursor.no_hardware_cursors`),
   on the desktop and on the login screen. It is set before the sections,
   so the machine layer's same line (vmwgfx, ADR 0036) repeats the same
   value and a person's own cursor line still wins.
3. **Light mode.** When every card draws in software by the rule `simurvan
   machine detect` uses (`machine.rs` `NO_3D`, or virtio without virgl;
   a test holds the two lists equal), blur, shadows and animations are off.
   It is applied at Hyprland's start and after every reload, after the
   whole config (the theme turns shadows on last). One card with 3D among
   others is not software; no card at all assumes nothing.
   `simurvan.gpu.light = false` in a person's own file keeps the effects.
4. **Hyprland's own word for its renderer is not read.** Hyprland 0.57.2
   stops its log file once the config is read (`debug:disable_logs` is on
   by default; `Compositor.cpp` calls `Logger::initCallbacks` after
   `STAGE_PRIORITY`) and creates its renderer after that
   (`STAGE_BASICINIT`), so the desktop's log never says `Renderer:`. A
   check that read it would never fire.

## On the lag Saman saw

On his VM the cursor was already Hyprland's (env.lua, ADR 0036) and
doctor names the desktop drawn with the GPU, so neither the cursor nor
light mode changes it. What doctor does name is the apps (the shell's bar
and panels included) drawn in software by `client.env`: every frame of
them is the CPU's. That is the plausible cause; ADR 0243 takes it up.
Doctor's "drawn with the GPU" comes from the driver alone: with VMware's
3D acceleration off, Mesa draws Hyprland with llvmpipe on vmwgfx too, and
nothing here sees that.

## What is tested, and what is not

- `tests/gpu_lua_test.sh` (CI, beside the lid test): gpu.lua under Lua 5.4
  with a stand-in for `hl` on made-up sysfs trees: VMware by driver and by
  PCI id, vboxvideo, qxl, the firmware's framebuffer, virtio with and
  without virgl, i915, a hybrid, no card; after the theme and after a
  reload; the person's own `light = false` and cursor line; the login
  screen's part; the list equal to `NO_3D`; the wiring.
- `tests/hypr_lua_check.py` loads the whole desktop config with gpu.lua on
  a vmwgfx tree against Hyprland 0.57.2's option list.
- Not checked: any real VMware or VirtualBox session; whether the
  pointer lags less; a vmwgfx card with 3D acceleration off.
