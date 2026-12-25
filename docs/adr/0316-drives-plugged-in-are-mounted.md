# ADR 0316: Drives plugged in are mounted

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0224 (the aarch64 copy), ADR 0264 (the Bluetooth agent: a command the shell runs, JSON lines out, answers in)
- Changes files: `crates/simurvan-cli/src/drives.rs` (new), `crates/simurvan-cli/src/main.rs`, `crates/simurvan-system/src/baseline.rs`, `shell/services/Drives.qml` (new), `shell/shell.qml`, `docs/CLI.md`; tests `tests/drives_test.sh`, `crates/simurvan-cli/tests/drives_bus.rs`

## Context

Alpha 3 plan item 8.5. A USB stick plugged in today is mounted only if
Files happens to be open, and an encrypted one never. UDisks2 already
knows each block device and whether it may be mounted without asking
(`HintAuto`: removable media, drives on USB or a card reader; never the
machine's own disks), and polkit already lets the person at the seat
mount and unlock removable media. Nothing asks it to.

Learned from another project's watcher, and kept:

- A cleartext device (`/dev/dm-1`, an encrypted drive once unlocked) has
  no hints of its own (`HintAuto` false); its encrypted drive's count
  (`CryptoBackingDevice`).
- UDisks2 announces a cleartext device before it records who unlocked it,
  and until then refuses that person's mount with `NotAuthorizedCanObtain`;
  nothing signals when the record is written, so that refusal is tried
  again for a few seconds.
- Listen to `InterfacesAdded` before reading the objects there, so a drive
  plugged in between is not missed.

## Decision

1. **`simurvan drives watch`**, a command the shell runs from its start and
   starts again when it ends (3 s, doubling to 5 min, as the Bluetooth
   agent). It talks to UDisks2 on the system bus (zbus, already ours).
2. **One pure decision, `drives::decide`.** A block is acted on only when
   the block its hints come from (itself, or a cleartext device's
   encrypted drive) is `HintAuto`, not `HintIgnore`, not `HintSystem`, and
   the block itself is not `HintSystem`. Then a filesystem not mounted is
   mounted, and an encrypted container still locked asks for its
   passphrase. Nothing else is done: no partition of the machine's own
   disks, encrypted or not, is ever mounted or asked about.
3. **Mount and unlock as the person, quietly**: `Filesystem.Mount` and
   `Encrypted.Unlock` with `auth.no_user_interaction`, so a refusal is a
   refusal, never a second password prompt from polkit. `AlreadyMounted`
   is no failure; `NotAuthorizedCanObtain` is tried again, 25 times every
   200 ms.
4. **The passphrase**: asked as `{"ask":"unlock","id":N,"device","label"}`,
   answered on stdin with `<id> <passphrase>` (the rest of the line,
   spaces its own) or `<id> no`. It is never on a command line, never in
   a line out (a refusal says only UDisks2's error name), and dropped
   after the call. A wrong one asks again. Each drive is asked about once
   until it is answered.
5. **The shell's part**, `Drives.qml`: holds the drives asking (`asks`:
   id, device, label), the last mounted and the last refusal, and sends
   answers. It shows nothing yet: the prompt for a passphrase, and any
   word on a drive mounted, come in their own change, with renders first.
   Until then an encrypted drive stays locked, as before.
6. **`udisks2`** joins the base set, in `BASE_TOOLS` until the aarch64
   copy carries it (ADR 0224). Without it the watcher waits.

## Tests

- `crates/simurvan-cli/src/drives.rs`: the decision (a stick mounted, one
  mounted left, a hidden, a system and a non-auto block never, a locked
  encrypted drive asks, an open one does not, an internal encrypted disk
  never, a cleartext device by its drive's hints and never by the root's);
  a block read from UDisks2's properties; answers parsed (a passphrase
  with spaces whole, bad lines refused); a drive asked about once.
- `crates/simurvan-cli/tests/drives_bus.rs`: the built command against a
  stand-in UDisks2 on a private bus: a stick there before it starts is
  mounted (quietly), the machine's own disk is not; an encrypted stick
  plugged in asks; a wrong passphrase is refused without it in the line
  and asks again with a new id; the right one, spaces and all, reaches
  Unlock whole and the cleartext is mounted; an internal encrypted disk
  appearing is never asked about.
- `tests/drives_test.sh`: the files (base set, the command, the decision's
  line, quiet calls, the retry, listen before look, once per drive, the
  passphrase never printed or kept, the shell's start and restart, CLI.md,
  this record), in CI.

Not checked: a real USB stick, card reader or encrypted stick; NTFS and
exFAT on a real drive (UDisks2's own drivers); polkit's rules on the
installed system; a drive pulled out while mounted; UDisks2 restarting
while the watcher runs.
