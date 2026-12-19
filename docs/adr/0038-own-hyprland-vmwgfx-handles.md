# 0038. Hyprland built by Simurvan, releasing vmwgfx's surface handles

- Status: accepted
- Date: 2026-12-03
- Refines: [0015](0015-quickshell-built-for-the-snapshot.md), [0036](0036-client-software-rendering-and-draw-watchdogs.md)

## Context

On VMware (Workstation, Fusion, ESXi) the guest's GPU driver is vmwgfx.
There, Hyprland refuses every buffer a client draws with the GPU, so the
login screen and the shell show nothing (ADR 0036, which works around it
by having every client draw in software).

What the upstream reports found:

- aquamarine issue 360 (https://github.com/hyprwm/aquamarine/issues/360,
  Hyprland 0.56.2, aquamarine 0.14.0, closed "not planned" on 2026-10-30):
  the compositor answers `zwp_linux_buffer_params_v1.create_immed` with
  `failed`, so the client's next `wl_surface.attach` names a buffer that
  does not exist and the client is disconnected. The reporter showed that
  Mesa's EGL on vmwgfx imports the very same buffers without complaint,
  and that `LIBGL_ALWAYS_SOFTWARE=1` given to the compositor leaves
  aquamarine with no renderer at all.
- Hyprland discussion 12966
  (https://github.com/hyprwm/Hyprland/discussions/12966, opened
  2026-01-11: kitty and alacritty die with "invalid arguments for
  wl_surface.attach" on VMware Workstation 17.5 with 3D on, while GNOME
  and niri work). A reply of 2026-08-31 traced it into the kernel:
  `CLinuxDMABUFParamsResource::commence()` test-imports each plane with
  `drmPrimeFDToHandle` and drops the handle with `drmCloseBufferHandle`
  (GEM_CLOSE); on vmwgfx that handle is a TTM surface handle, which
  GEM_CLOSE does not know, and the buffer is refused. It proposed releasing
  it with `DRM_VMW_UNREF_SURFACE` from userspace, and said the lasting fix
  may belong in vmwgfx or libdrm. A reply of 2026-09-01 tested that on
  VMware Workstation with Hyprland 0.56.2: for its 60-second test, no
  dmabuf errors, and Chromium, Quickshell and others drew with the GPU
  (SVGA3D), without `LIBGL_ALWAYS_SOFTWARE`. One configuration, one
  tester.
- Hyprland issue 16175 (https://github.com/hyprwm/Hyprland/issues/16175,
  2026-09-07, closed "not planned": Hyprland takes reports as
  discussions) is the tracking copy of the same diagnosis ("Failed to close
  dmabuf handle" about 30 000 times a minute).
- The code is unchanged in Hyprland 0.57.2 (the snapshot's) and on
  Hyprland's main branch as of 2026-12-03: no upstream fix exists.

What Linux does (drivers/gpu/drm/vmwgfx, read on 2026-12-03):

- `vmw_prime_fd_to_handle` (vmwgfx_prime.c) first tries
  `ttm_prime_fd_to_handle`, which for a dmabuf vmwgfx exported for a
  surface returns the TTM object's handle and adds one reference for this
  file (`ttm_ref_object_add`); only when that fails does it fall back to
  GEM.
- The TTM handles start above every possible GEM handle
  (ttm_object.c: `idr_init_base(&tdev->idr, VMWGFX_NUM_MOB + 1)`, with the
  comment that GEM handles are 1..VMWGFX_NUM_MOB). So GEM_CLOSE on a TTM
  handle cannot close some other buffer; it fails.
- `DRM_VMW_UNREF_SURFACE` (ioctl 10, allowed on render nodes) is
  `vmw_surface_destroy_ioctl`, which is `ttm_ref_object_base_unref` on the
  handle: it drops exactly the reference the import took.

## Decision

1. **Simurvan builds Hyprland** (`packaging/hyprland`), the way it builds
   Quickshell (ADR 0015): Hyprland's own release tarball, on Simurvan's
   Arch snapshot, signed and served from `[simurvan]`, which pacman reads
   before Arch's. The version is the snapshot's with Arch's pkgrel and one
   more number (`0.57.2-2.1`). The libraries it links are dependencies by
   soname, so pacman never pairs it with a library it was not built for.
   x86_64 only for now: aarch64 (VMware Fusion on Apple silicon among
   others) keeps Arch Linux ARM's Hyprland until the aarch64 build can
   carry it too. The aarch64 copy and build (`aarch64-snapshot.sh`,
   `build-aarch64.sh`) read only PKGBUILDs whose `arch` has aarch64 (or
   `any`): hyprland stays a copied package there, and its x86_64 build
   dependencies are no roots, so the aarch64 lock does not change.

2. **One patch, written for Simurvan.** `simurvan-drm-handles.hpp`
   (BSD-3-Clause, Hyprland's licence, so it can be offered upstream as it
   is) holds two functions: `driverIsVmwgfx(fd)` (asked once per device)
   and `releaseImportedHandle(fd, handle, vmwgfx)`: GEM_CLOSE first, as
   Hyprland does; only when that fails with EINVAL on vmwgfx, and the
   handle fits vmwgfx's signed 32-bit surface id, `DRM_VMW_UNREF_SURFACE`.
   `vmwgfx-dmabuf-handles.patch` makes `commence()` release through it and
   log the handle, the plane and each errno when both fail. Every other
   driver runs Hyprland's behaviour exactly: one GEM_CLOSE, and its failure
   is a failure. The build stays off the network (no FetchContent) and does
   not read Simurvan's git state.
   Where it differs from the fallback proposed upstream: the driver is asked
   once per device, not on every failed close; the second ioctl is only for
   GEM_CLOSE's EINVAL (a handle it does not know), not for any failure; the
   ioctl number and argument come from libdrm's `vmwgfx_drm.h` (the
   kernel's uAPI) instead of copies; the log says which call failed and
   why; and the function has its own unit test.

3. **The software default on vmwgfx stays** (ADR 0036): `client.env`
   still has every client draw in software on vmwgfx, and both watchdogs
   stay as they are. The fix has not run on VMware (below), so it is not
   allowed to decide what a first boot on VMware looks like. It still
   matters now: a client that ignores the software set (its own GL or
   Vulkan) is no longer refused. A person can try GPU drawing by taking the
   variables out of `client.env` (docs/ISO.md); the watchdogs catch a
   black screen. The default changes only after a run on real VMware shows
   the greeter and the shell drawn with the GPU, in its own change.
   Amended by ADR 0243 for the lock screen only: hyprlock tries the GPU
   first on vmwgfx, and its guard starts it again in software when it
   dies.

4. **Snapshot moves follow Arch's Hyprland.** `packaging/move-snapshot.sh`
   reads the new day's `hyprland`: the same pkgver with a new Arch pkgrel
   (a rebuild, often for a library's new soname) gives
   `pkgrel=<Arch's>.1`; another pkgver stops the move with what to do (new
   source and checksum, the patch checked against it). The Move snapshot
   workflow commits the PKGBUILD with the rest.

5. **Built where Quickshell is built.** The Packages workflow builds
   Hyprland only when its version is not in testing yet (a rebuild is
   never the same bytes). The ISO build takes the published, signed file,
   or one built by an earlier ISO E2E run for the same PKGBUILD and
   snapshot (its own cache), or builds it. The image and the installer
   (step 9) install it over Arch's and check it with `pacman -Qkk`; the
   image build refuses an image whose `hyprland` is not this build.

## What is tested, and what is not

Tested in CI:

- `tests/hyprland_patch_test.sh` (CI, job "Build and test on Arch
  Linux"): the PKGBUILD's checksums; the release function against
  stand-ins for libdrm, compiled with the real libdrm headers and
  `-Wall -Wextra -Werror` (GEM handles close once with nothing else; a TTM
  surface handle on vmwgfx is released with `DRM_VMW_UNREF_SURFACE` and the
  handle as `sid`; no second ioctl on another driver, on an errno other
  than EINVAL, or for a handle above `INT32_MAX`; driver names matched by
  length, `vmwgf` and `vmwgfx2` are not vmwgfx; the version is freed); the
  patch applies to the exact source tarball (checksum first) with no fuzz,
  and no bare GEM_CLOSE is left in linux-dmabuf.
- The PKGBUILD's `check()`: the packaged binary carries the patched code.
- `tests/move_snapshot_test.sh`: a rebuild is followed, a new Hyprland
  stops the move and writes nothing, a day without Hyprland is refused.
- ISO E2E: the ISO is built with this Hyprland; the installed system's
  `hyprland` is the Simurvan build, whole (`pacman -Qkk`), and the running
  desktop's Hyprland is its binary. Every existing desktop check runs on
  it, including the GPU matrix (standard VGA, virtio-vga, virtio-gpu-pci,
  qxl-vga, bochs-display: the greeter and the desktop judged by their
  pixels), the watchdog case and the VMware SVGA case.

Not tested, and not claimed:

- **vmwgfx itself.** QEMU's VMware SVGA has no pitchlock, so Linux's
  vmwgfx refuses it (QEMU bug 1037606, "Won't Fix"; tests/e2e/README.md),
  and no hosted CI runner offers VMware. No run in this project has
  executed the vmwgfx path of the patch. That it fixes VMware rests on the
  kernel code above, the upstream reports, and one upstream tester's
  report of the same approach; it is not shown here. A manual run of the
  next ISO on VMware Workstation with 3D acceleration is the open check.
- aarch64 (decision 1).

## Consequences

- One more package Simurvan follows by hand: a new Hyprland is a new
  PKGBUILD version here, its patch checked against it, tested like any
  change. The weekly snapshot move stops for it instead of shipping a
  Hyprland that does not match its libraries.
- An ISO build or Packages run that has to build Hyprland takes longer
  (the ISO E2E build job and the Packages job have 90 minutes); once a
  version is published or cached, nothing is rebuilt.
- When upstream fixes the release itself, this patch goes and, if nothing
  else is left, so does the build.
