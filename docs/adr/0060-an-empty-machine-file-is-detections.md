# 0060. An empty machine-layer file is detection's, and every machine-layer write is synced

- Status: accepted (2026-12-07); bug fix found by the 2026-12-06 code audit (CR-05)
- Date: 2026-12-07
- Amends: decision 2 of [0028](0028-one-home-for-simurvan-files.md) (which machine files detection replaces, and what doctor says of them)

## Context

ADR 0028 decision 2 says a file `simurvan machine detect` wrote starts
with its marker line, detection replaces only such files, and doctor
names each machine file's writer: detected, installer or admin.

`simurvan machine detect` runs at every boot (`simurvan-machine.service`)
and wrote `monitors.lua`, `env.lua`, `client.env` and `machine.txt` with a
plain write and rename: no `fsync` of the file or of `/etc/simurvan`. A
power cut shortly after such a boot can leave a file empty, most likely
on its first creation. An empty file has no marker line, so from then on
every boot printed "kept (the admin's file)" and doctor called it the
admin's: scaling and the GPU quirks stopped following the hardware for
good, and nothing warned.

## Decision

1. A machine-layer file that is empty or holds only whitespace is
   detection's: the next `machine detect` writes it. An admin who wants
   none of detection's lines removes the marker line and keeps a file of
   their own; an empty file is never that choice.
2. Detection writes through the CLI's one atomic write: a temp file in the
   same directory, `fsync`, rename, `fsync` of the directory, and the temp
   file removed when any step fails.
3. Doctor's `layers` check names such a file `(empty)` and warns, with
   `sudo simurvan machine detect` as the way on; a file it cannot read is
   `(unreadable)`, never the admin's.

## Consequences

- A power cut during the boot that wrote the machine layer costs at most
  that boot's detection, never the hardware following from then on.
- Doctor's words for a machine file are now detected, installer, admin,
  empty or unreadable.
- Not verified on real hardware: the power-cut window itself (the fix is
  the sync and the empty-file rule; both are unit-tested).
