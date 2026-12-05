# 0039. A faster install, measured step by step

- Status: accepted
- Date: 2026-12-04

## Context

Saman asked for the install to take about 20 s. The installer counted
105.2 s for a whole install in the ISO E2E install job (run 47222098652,
release ISO, 2-vCPU GitHub runner), and nothing showed where that time
went: the steps printed no seconds and the commands inside them none.

## Decision

1. **Every install says where its time went.** Each step's `ok` line
   carries its seconds, and the installer's log carries each command
   with the second it started and how long it ran. The ISO E2E publishes
   both from every install (`install-steps.tsv`, `install-timeline.tsv`,
   `tests/e2e/install_timeline.py`), on the encrypted dual-boot install
   too, and the speed summary shows the steps.
2. **The live system's files are copied beside the archive.** The files
   the image shares with the live system (ADR 0027) were copied after the
   archive was unpacked, one at a time, from archiso's own mount of the
   live root, which decompresses squashfs on one processor: 55 s. They
   are now copied by threads of their own while tar unpacks the archive
   (the two write disjoint files), read from a second read-only mount of
   the live root image with `threads=percpu`, each checked against its
   SHA-256 as it is written. When that mount cannot be made, the files are
   read from the live root, checked the same way.
3. **One sync, before the mark.** No file is synced as it is written; one
   `sync` before the installed mark (step 12) makes a power cut leave an
   unmarked install (run it again) or a whole marked one, never a marked
   one missing files.
4. **Nothing done twice.** A package the image already holds in exactly
   that build is not copied over again before `pacman -Qkk` checks it, and
   `fc-cache` updates only the caches out of date (no `-f`).
5. **The boot images stay `mkinitcpio -P`.** Building the preset's two
   images side by side was tried and measured against `mkinitcpio -P`:
   install job 15 s and 18 s with `-P`, 13 s side by side; encrypted dual
   boot 15 s with `-P`, 18 s side by side (runs 47222098652, 47231049804,
   47235727710). That is within the runners' spread either way, not a
   gain worth a second copy of the preset's options in the installer.
6. **LUKS is unchanged.** Formatting with a volume-key file would skip one
   argon2id unlock (about 2 to 5 s of the 12 s step 4 takes when
   encrypted) at the same strength, but puts the volume key in a file the
   installer must create and destroy safely; not done without a test of
   its own on real hardware.

## Measured

The installer's own seconds, ISO E2E install job (unencrypted, 2 vCPUs).
Before: run 47222098652 (9bc84973, release ISO). After: runs 47231049804
(77dac884) and 47235727710 (f78f50be, decision 5 as decided), fast ISO.
The two ISOs differ in compression (ADR 0037); the live copy in
particular reads xz before and zstd after, so the copy's gain is part
this change and part the compression. The whole install VM
(boot of the live ISO to power-off) gives a same-compression comparison:
440, 453 and 454 s on the fast ISOs of PR #110 before, 378 and 379 s after.

| Step | before | after (77dac884) | after (f78f50be) |
|---|---|---|---|
| 7 Install the base system | 77.0 s | 35.4 s | 29.8 s |
| — archive unpack | 17 s | 26 s, with the live copy beside it | 24 s, likewise |
| — live system's files | 55 s, after the archive | 1 s after the archive ends | 0 s after it |
| — `pacman-key --populate` | 5 s | 8 s | 4 s |
| 10 Add Simurvan | 20.6 s | 14.4 s | 18.7 s |
| — boot images | 15 s (`mkinitcpio -P`) | 13 s (side by side) | 18 s (`mkinitcpio -P`) |
| the rest (1–6, 8, 9, 11, 12) | 7.6 s | 8.0 s | 8.3 s |
| **whole install** | **105.2 s** | **57.8 s** | **56.8 s** |
| install VM, live boot to power-off | 491 s | 378 s | 379 s |

The other installs of the same commits: GPU job (unencrypted) 42.0 s
and 64.8 s; dual boot (encrypted) 101.2 s and 98.6 s (LUKS formatting
12.1 s and 11.3 s, step 7 60.9 s and 62.3 s).

## Floor, and the 20 s target

On these runners the install is bound by two processors: unpacking the
archive (zstd) into btrfs with zstd compression, while the live files
are read and checked, takes 24 s or more; the keyring 4 to 8 s; the two
boot images 13 to 18 s; the rest about 8 s. That puts the floor of this
design near 45 s unencrypted (42.0 s is the best seen, about 57 s in
both install-job runs) and about 12 s more encrypted. **20 s is not
reachable on 2-vCPU runners** without dropping work the install needs
(the keyring, the boot images built for this machine, the checks of
every file). Real hardware, with more processors and a faster disk, has
not been measured; nothing here says what it takes there.

## Consequences

- Every ISO E2E run shows the install's steps and commands with their
  seconds, so a slower step is seen in the run that made it slower.
- `INSTALL_BUDGET_S` stays 150 s (ADR 0037): it is lowered only once three
  runs show the new times hold.
- The installer reads the live root image twice at once during step 7; a
  medium too slow for that only makes the step slower, never wrong: every
  file is checked against its SHA-256.

## Amendment (2026-12-05): the boot images side by side on four processors

Decision 5 stands for two processors. [ADR 0051](0051-the-install-in-ninety-seconds-held-in-ci.md)
builds the two images side by side on a machine with four processors or
more and 2 GiB available, keeps `mkinitcpio -P` below that, and replaces
the 150 s `INSTALL_BUDGET_S` named under Consequences by a budget on the
installer's own clock (90 s for the install job).
