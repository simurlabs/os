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
   a block with no encrypted drive behind it is not `HintSystem` itself.
   A cleartext device has no drive of its own, so UDisks2 marks it a
   system block; its own mark does not count, its drive's does (the
   root's cleartext stays untouched: its drive is a system disk). Then a filesystem not mounted is
   mounted, and an encrypted container still locked asks for its
   passphrase. Nothing else is done: no partition of the machine's own
   disks, encrypted or not, is ever mounted or asked about.
3. **Mount and unlock as the person, quietly**: `Filesystem.Mount` and
   `Encrypted.Unlock` with `auth.no_user_interaction`, so a refusal is a
   refusal, never a second password prompt from polkit. `AlreadyMounted`
   is no failure; `NotAuthorizedCanObtain` is tried again for both calls,
   25 times every 200 ms.
4. **The passphrase**: asked as `{"ask":"unlock","id":N,"device","label"}`,
   answered on stdin with `<id> unlock <passphrase>` (the rest of the
   line, spaces its own; the word before it keeps a passphrase that is
   the word `no` a passphrase) or `<id> no`. It is never on a command line, never in
   a line out (a refusal says only UDisks2's error name), and dropped
   after the call. A wrong one asks again. Each drive is asked about once
   until it is answered, and not again once opened here (until it is
   pulled out or UDisks2 leaves).
5. **What comes and goes.** A drive plugged in and one pulled out arrive on
   one stream, in the bus's order (`InterfacesAdded` and
   `InterfacesRemoved` of UDisks2's object manager), so a stick pulled out
   and plugged straight back is forgotten before it is asked about again.
   A drive pulled out takes its questions (`{"cancel":N}`), and an answer
   to a question gone unlocks nothing. A signal only says where to look:
   what is done is read from UDisks2 itself. UDisks2 leaving the bus
   cancels every question (`{"cancel":0}`) and says `waiting`; a new owner
   is looked at whole, as at the start, since nothing it held before it
   took the name is announced again. UDisks2 leaving also forgets every
   drive opened here (one can be swapped while it is away); question ids
   keep counting up, so an old answer never matches a new question.
   Only the signals of the owner looked at last count: the owner changes
   and the signals come on two streams, so a departed owner's queued
   removal could otherwise cancel its successor's question about a drive
   at the same place, and anyone else on the bus could cancel one too
   (Greptile on #373).
   The owner found at the start is queued before any owner change is
   forwarded (the stream of changes is opened first), so it never
   overwrites a newer owner; an owner replaced at once, with no leaving
   between, forgets every question and mark as a leaving does
   (Greptile and CodeRabbit on #373).
6. **Only the drive meant.** A path is reused when a stick is pulled out
   and another plugged into the same port, before the removal is seen.
   Each question keeps the drive as it was read (device, label and
   `IdUUID`); an answer is used only while the path still holds that
   drive, else its question is cancelled and the path looked at afresh.
   A Mount or an Unlock tried again after `NotAuthorizedCanObtain` looks
   first, and stops once the path holds another drive (CodeRabbit on
   #373).
7. **One worker.** The signals, the owner changes and the shell's answers
   are only handed, in the order they come, to one worker, which alone
   calls UDisks2 and alone holds the questions. A thread that reads
   signals never waits on a reply (a burst of signals cannot stall the
   reading of the reply it waits for), and nothing the worker knows
   changes under it: no look at a drive begun before an unlock or a
   removal finishes after it. A call UDisks2 never answers ends after
   2 min. The bus itself closing ends the watcher (exit 3), so the shell
   starts it again.
8. **The shell's part**, `Drives.qml`: holds the drives asking (`asks`:
   id, device, label), the last mounted and the last refusal, and sends
   answers; a cancel takes a question away. It shows nothing yet: the prompt for a passphrase, and any
   word on a drive mounted, come in their own change, with renders first.
   Until then an encrypted drive stays locked, as before.
9. **`udisks2`** joins the base set, in `BASE_TOOLS` until the aarch64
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
  Unlock whole and the cleartext (a system block, as UDisks2 marks it) is
  mounted; an internal encrypted disk appearing is never asked about; a
  stick asking pulled out takes its question, an answer to it unlocks
  nothing, plugged back it is asked afresh, and its passphrase `no`
  unlocks it; UDisks2 leaving cancels and waits, and coming back with a
  stick already there mounts it.
- `tests/drives_test.sh`: the files (base set, the command, the decision's
  line, quiet calls, the retry, listen before look, once per drive, the
  passphrase never printed or kept, the shell's start and restart, CLI.md,
  this record), in CI.

Not checked: a real USB stick, card reader or encrypted stick; NTFS and
exFAT on a real drive (UDisks2's own drivers); polkit's rules on the
installed system (a cleartext device mounted as the person who unlocked
it is UDisks2's own rule, which the retry waits for); a drive pulled out
while mounted.
