# ADR 0309: dm-crypt works inline only with hardware AES

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Amends: ADR 0032 point 2 (no dm-crypt work queues on SSDs)
- Changes files: `crates/simurvan-system/src/arch.rs` (`Arch::cpu_feature_key`, `Arch::hardware_aes`), `crates/simurvan-install-core/src/steps.rs` (`luks_tuning`), `crates/simurvan-doctor/src/storage.rs` (the fix the TRIM warning gives); unit tests in each

## Context

ADR 0032 opens the encrypted root with `--perf-no_read_workqueue
--perf-no_write_workqueue` on every disk that does not spin. The flags
make dm-crypt encrypt in the task that submits a write and decrypt in the
I/O completion path, instead of handing both to its work queues.

That is right when encryption is cheap. It is not on a CPU without AES
instructions: the kernel falls back to its generic C AES (`aes-generic`),
many times slower, and that cost lands in the writing task and the
completion path, which the work queues existed to spare. The work that
made these flags (Cloudflare's, upstream in Linux 5.9) says so in its own
caveats: "the whole setup assumes hardware-accelerated crypto" (Vault
2020 talk, "Speeding Up Linux Disk Encryption"), and dm-crypt's own
review noted the bypass trades throughput for latency even with crypto
hardware. Our installer never asked what the CPU can do.

Such CPUs exist where Simurvan installs: Intel Celeron, Pentium and Atom
models without AES-NI before Goldmont, older AMD and VIA chips, and arm64
boards whose cores lack the Armv8 Cryptographic Extension (a Raspberry
Pi 4's Cortex-A72 among them).

## Decision

1. `Arch::hardware_aes(cpuinfo)` (simurvan-system) reads the first
   processor's feature line, `flags` on `x86_64` and `Features` on
   aarch64 (`Arch::cpu_feature_key`), and says yes only for the whole
   word `aes`: AES-NI, or the Armv8 Cryptographic Extension. `vaes`
   alone, the other architecture's line, or a text that cannot be read
   is no.
2. The installer bypasses the work queues only on a disk that does not
   spin **and** with hardware AES. Discards are decided as before.
3. Doctor's TRIM warning gives the same rule in the command it prints:
   the work-queue flags only on a disk that does not spin with a CPU that
   has hardware AES; otherwise `--allow-discards` alone.
4. One rule, one place: both read `Arch::hardware_aes`, so the installer
   and doctor cannot disagree.

## Consequences

- On a CPU with AES-NI or the Armv8 Cryptographic Extension, nothing
  changes, the Nitro 5 and the CI virtual machines (`-cpu host`)
  included.
- On a CPU without them, the encrypted root keeps dm-crypt's work queues:
  software AES runs on dm-crypt's own threads, and writes no longer stall
  the task that makes them.
- Installs made before this keep what their LUKS2 header holds; doctor
  does not rewrite it (that needs the passphrase).

## Tests

Unit: `hardware_aes` reads `aes` on each architecture's own line, never
`vaes`, never the other architecture's line, and no on an empty text;
`luks_tuning` gives the work-queue flags on a non-spinning disk only with
AES-NI (none with no CPU facts, none without AES, none on a spinning
disk); doctor's fix carries them only on a non-spinning disk with AES.
The tuning test fails before this change (it bypassed the queues with no
CPU facts at all).
