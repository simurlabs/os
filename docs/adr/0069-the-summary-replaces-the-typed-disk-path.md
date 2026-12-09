# 0069. The summary replaces the typed disk path

- Status: accepted (2026-12-08, Saman)
- Date: 2026-12-08
- Supersedes: the typed-path sentences of [0022](0022-native-installer.md) decision 5 ("Erasing needs the disk's path typed back") and of [0023](0023-dual-boot-free-space-and-boot-look.md) decision 1 ("Confirming still needs the disk's path typed back")

## Context

Saman tried the guided installer on 2026-12-08 and found it immature: it
asked for `/dev/...` to be typed, showed ADR numbers, file counts, package
names and hardware table rows, and felt as if an error could come at any
moment. He asked for arrows and Enter on every screen, no typed device
path, a summary that asks "Are you sure?", the technical lines in the log
instead of on the screen, one font and a palette from his Simurgh logo.

Typing the path back was the one guard against erasing the wrong disk. It
asks a person to read and copy a name (`nvme0n1`) that says nothing about
which disk it is, and a typo only sends them back. The guard that matters
is that the person sees which disk, what is on it and what will happen,
and that nothing can start by accident.

## Decision

1. **The disk is chosen from a list.** *Disk* shows one card per disk:
   its model and size, a map of what is on it drawn to scale and the same
   in words (`Windows 512 GB · free 288 GB`). The device's short name is
   only a dim tag; no screen asks for a path.
2. **The summary shows everything, then asks.** *Summary* replaces *Look
   again*: every answer, the disk by model and size, the disk now and
   after as two maps with words, and the consequence in one sentence
   (everything on the disk is erased, or nothing else on it is changed).
3. **Two deliberate choices, each starting on the way back.** The summary's
   buttons start on *Change something*; *Install Simurvan* is reached only
   by an arrow move, then Enter. It opens "Are you sure?", whose buttons
   start on *Go back*; *Erase and install* (or *Install*, into free space)
   is again reached only by an arrow move, then Enter. A held or stray
   Enter never starts an install.
4. **Only the plan shown is confirmed.** The plan drawn on the summary is
   kept; at the second Enter the plan is made again from the answers and
   confirmed only if it is the same (`Plan::confirm_shown`). If an answer
   or the disk changed since, nothing starts and the person is told to
   look again.
5. **What was guarded stays guarded.** The battery is read and the boot
   medium's verdict is checked at the second Enter, as before (ADR 0025);
   the recovery key's last group is still typed back on *Done* (ADR 0027
   decision 4). Unattended installs keep `ERASE`, which must repeat the
   disk's path (`Plan::confirm`).
6. **Technical lines go to the log.** The medium check's file count and
   key, the hardware table's packages and kernel options, each step's
   commands and files are written to `/run/simurvan/install.log`; the
   screens say the same things in words. *Installing* keeps the details
   one Enter away.

## Consequences

- `Plan::confirm` (the typed path) is used only by `--answers`; the
  guided installer uses `Plan::confirm_shown`.
- Tests that asserted technical text on screen now assert it in the log;
  every safety check is kept and two tests prove the new guard (a typed
  path starts nothing; only the summary and its question start the
  install).
- The ISO E2E drives the summary with keys instead of typing `/dev/vda`.
