# ADR 0253: A VMware guest comes up at the host's screen size

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Builds on: ADR 0042 (the hardware table), ADR 0046 (the plan read again at every boot), ADR 0238 (display modes up to the screen's native one)
- Changes: a hardware row, `vmware-guest`, installs `open-vm-tools` and enables `vmtoolsd.service` on a VMware virtual machine; ADR 0042 decision 4 (no row for virtual machines) now holds for their GPUs only

## Context

Saman (2026-12-21, after installing main's ISO in VMware Workstation on a
1920x1080 monitor): the screen came up at 1280x800, stretched by the host
to fill the monitor, and the Display page did not offer 1920x1080.

`hyprctl monitors` showed `Virtual-1` at `1280x800@60`, physical size 0x0,
with 1920x1080 among its modes. VMware's virtual GPU (vmwgfx) prefers the
size the host gives it; with no guest tools to give one, it prefers
1280x800. Every screen comes up at its preferred mode (ADR 0238 decision
5), and the Display page offers nothing above the preferred mode (ADR 0238
decision 1), so both stayed at 1280x800. On a real screen the preferred
mode is the panel's own (its EDID), so this is VMware's alone.

## Decision

1. **VMware's guest tools are part of a VMware machine.** The row
   `vmware-guest` fires on `/sys/class/dmi/id/sys_vendor` matching
   `VMware*`, installs `open-vm-tools` from Arch's repositories and
   enables `vmtoolsd.service`. Its resolutionKMS plugin tells vmwgfx the
   size of the host's window or screen, which becomes the screen's
   preferred mode: the one the screen comes up at, and the largest the
   Display page offers. Nothing else changes: the rule for every screen
   stays `mode = "preferred"`, and the page's cap stays as it is.
2. **Matched by the machine, not the GPU.** VirtualBox's VMSVGA adapter
   uses VMware's PCI id and vmwgfx too, but its sys_vendor is its own, so
   it does not get VMware's tools. Its own guest additions, and QEMU's
   agents, are not added here.
3. **Machines installed before.** The plan is read again at every boot
   (ADR 0046): an installed VMware machine records the new row after the
   update that brings this table, and installs it at the next boot with a
   network, through `simurvan-hardware-later`.
4. **Only the service.** `vmware-vmblock-fuse.service` (dragging files
   between host and guest) and `gtkmm3` (the clipboard between them) are
   not added: only what the screen needs.

## Consequences

- A VMware machine comes up at the host's size; the Display page offers
  modes up to it.
- The ISO's driver cache carries `open-vm-tools` (it carries every package
  the table can give), so an install without a network gets it too.
- Not checked: VMware itself. That vmtoolsd's resolutionKMS starts under
  this session and sets the preferred mode before the desktop starts, that
  the desktop follows when the host's window is resized later, and the
  live ISO (which installs no hardware rows) are not verified; the row is
  unit-tested on a fixture of a VMware machine.

## Tests

- `hardware_plan` unit test `a_vmware_machine_gets_its_guest_tools_and_no_gpu_driver`
  on `tests/fixtures/hardware/vmware-workstation.txt`; QEMU's fixtures
  still fire nothing.
- `hardware_install`'s check that `tests/e2e/iso-guest.sh` names every
  package of the table (`open-vm-tools` added to its pattern).
