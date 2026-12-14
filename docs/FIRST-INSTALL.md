# First install on a real machine

Everything below has passed in CI on virtual machines (QEMU + OVMF,
x86_64 UEFI): the guided install, the free-space install next to a
dual-boot disk, LUKS2, Limine, updates, undo, rollback, power cuts, a
failed trial boot coming back by itself. None of it has run on real
hardware or next to a real other system. This page is the checklist for the
first time it does, and what to send back.

## Before

- Back up anything on the machine you cannot lose.
- UEFI x86_64 only. Secure Boot off (Simurvan's Limine and the ISO are not
  signed; with Secure Boot on the ISO does not start).
- Next to another system: shrink its partition with its own disk tool so at
  least 20 GiB are unallocated; turn off Fast Startup; if BitLocker is on,
  have the recovery key at hand (a changed boot order can make that system ask
  for it once).
- Network: an ISO that carries the system image installs without one; a
  cable works by itself, and for Wi-Fi press W on the installer's first
  screen.

## The USB stick

- The ISO is the artifact `iso-under-test` of the ISO E2E run on the
  commit you install (Actions, that run, Artifacts).
- Write it as a whole-disk image (`dd if=simurvan-*.iso of=/dev/sdX
  bs=4M oflag=sync status=progress`, Etcher, or Rufus), or copy it as a
  file onto a Ventoy stick.
- That ISO is signed with a throwaway key, not the release key, so the
  installer says in amber "The USB stick is intact, but not signed by
  Simurvan's release key" (ADR 0146). That is expected for it; a release
  ISO is checked as `docs/INSTALL.md` says.
- Boot it from the firmware's boot menu in UEFI mode.

## During

- Whole disk, or the free space next to the other system; encryption optional.
- If anything stops with an error screen, take a photo of it.

## After the first boot

Run and keep the output:

```
simurvan doctor
efibootmgr -v
lsblk -f
journalctl -b -p warning --no-pager | head -n 200
```

Then reboot once and, next to another system, start that system once from the
Limine menu and come back. Send the photos and outputs either way.

## What counts

The 30 days of daily use (ROADMAP, phase 1 exit criterion) start on a
machine installed this way that passed `simurvan doctor`.
