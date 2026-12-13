# 0141. The encrypted root's memory cost is asked for, and what it got is logged

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0024](0024-disk-encryption-and-choices-by-keyboard.md) ("argon2id, its defaults": the memory cost is no longer left to the default). Builds on [0032](0032-trim-through-encryption.md) (options stored in the header). Edits neither.
- Audit IC-17 (info).

## Context

Step 4 ran `cryptsetup luksFormat --pbkdf argon2id` with no memory cost.
cryptsetup then benchmarks for about 2 s and caps the memory at half the
machine's RAM, and on a machine under 4 GiB without swap at half of the
memory free at that moment (libcryptsetup `lib/utils_pbkdf.c`,
`pbkdf_adjusted_phys_memory_kb`, which reads `_SC_AVPHYS_PAGES`). On the
live system that is the worst moment: the medium may be copied to RAM and
the page cache is full of the install's own files, so a 2 GiB machine
could get a slot far below the 1 GiB the installed system would have
afforded at every later boot, and nothing recorded it.

## Decision

1. **Asked:** `--pbkdf-memory` is 1 GiB (cryptsetup's own LUKS2 default,
   `LUKS_MEMORY_MAX_KIB`) or half of `MemTotal` when that is less: the
   most cryptsetup itself would take, and what the installed machine can
   always spare at boot. When `/proc/meminfo` cannot be read, nothing is
   asked and cryptsetup decides as before.
2. **Still bounded by cryptsetup:** its benchmark still runs, so the cost
   stays inside its 2 s, and its free-memory cap on a small machine
   without swap still applies. Forcing the cost past it would need
   `--pbkdf-force-iterations` (a fixed time cost, no benchmark), a
   trade-off not taken here.
3. **Logged:** after the format, `cryptsetup luksDump
   --dump-json-metadata` is read and the install log (the journal) says
   the passphrase slot's memory, passes and threads beside what was asked,
   and when cryptsetup took less. A dump that cannot be read is said too;
   it never stops the install.

## Consequences

- Most machines get the 1 GiB slot they got before, now asked for; small
  ones get the most their RAM allows instead of what the moment left; a
  weak slot is visible in the install log.
- The recovery key's PBKDF2 slot is unchanged.
