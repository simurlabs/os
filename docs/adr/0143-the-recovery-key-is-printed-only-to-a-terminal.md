# 0143. The unattended install prints the recovery key only to a terminal

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0027](0027-image-install-rescue-and-verified-boot.md) decision 4 (the recovery key) for the unattended install of [0022](0022-native-installer.md) (`--answers`). Edits neither.
- Audit RC-22 (info).

## Context

An encrypted install makes a recovery key and keeps it only in
`/run/simurvan/recovery-key` on the live system's tmpfs (root's, 0600, in a
0700 folder), never in the journal or the install log. The guided install
shows it on *Done*. The unattended install (`--answers FILE`) printed it
on stdout at the end, whatever stdout was: run over a serial console that
is captured, under CI, over ssh with a logged session or into a pipe, the
disk's second key ended up in a log the install does not control.

## Decision

1. The unattended install prints the key only when its stdout is a
   terminal (`isatty`), where a person reads it.
2. Otherwise its last lines name the file instead: not printed, where it
   is, that it is root's and in memory only, and to copy it somewhere safe
   before the reboot.
3. The key's file, its mode and its life are unchanged; the guided install
   is unchanged (it always runs on a terminal).

## Consequences

- A captured or piped unattended install no longer carries the key; whoever
  runs it reads the file (`sudo cat /run/simurvan/recovery-key`) before
  rebooting, as the dual-boot E2E already does.
- A person at the console sees the same line as before.
- Not taken: an answers-file switch to print it anyway; nothing asked for
  one.
