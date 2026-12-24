# 0032. TRIM passes through the encrypted root; no dm-crypt work queues on SSDs

- Status: accepted; point 2 amended by ADR 0309 (the work queues are bypassed only with hardware AES)
- Date: 2026-12-02

## Context

Encryption is on by default (ADR 0027 E). dm-crypt drops discards unless
the volume is opened with `allow-discards`, so neither btrfs's automatic
async discard nor `fstrim.timer` (ADR 0029) ever reached the SSD: free
space was never trimmed, and writes slow down and wear grows over months.
dm-crypt also queues every read and write through its own work queues,
which only adds latency on a fast disk that does not spin.

## Decision

1. The installer opens the new LUKS2 volume with `--persistent`, so the
   flags live in the header: every later open (sd-encrypt at boot, rescue,
   a manual `cryptsetup open`) uses them, with no kernel parameter.
2. `--allow-discards` when the disk takes TRIM (`queue/discard_max_bytes`
   > 0); `--perf-no_read_workqueue --perf-no_write_workqueue` when it does
   not spin (`queue/rotational` = 0). A disk whose sysfs cannot be read is
   left as dm-crypt's defaults.
3. Trade-off, accepted: with discards an observer of the raw disk can see
   which blocks are free (the file system type and roughly how full it
   is), never their contents. This is the same choice most distributions
   make for SSDs; the gain in speed and life of the disk outweighs it.
4. Doctor's `storage` check: on an encrypted root whose disk takes TRIM,
   a dm device that does not pass discards on is a warning with the one
   command that fixes it (`cryptsetup refresh --persistent …`, which asks
   for the passphrase). Older installs are not changed unattended, since
   that needs the passphrase.

## Test

- Unit: tuning per disk (NVMe with TRIM, spinning disk without, a disk
  that cannot be read, a non-spinning disk without TRIM); doctor on a
  sysfs fixture (warns without, passes with, passes when not encrypted or
  when the disk takes no TRIM).
- Dual-boot ISO E2E, disk attached with `discard=unmap`: the header's
  flags, `fstrim -v /` trims a non-zero amount through LUKS, doctor says
  "TRIM reaches the disk".
