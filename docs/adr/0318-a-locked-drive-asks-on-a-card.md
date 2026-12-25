# ADR 0318: A locked drive asks on a card

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0316 (drives plugged in are mounted, encrypted ones asked about), ADR 0194 (notification cards), ADR 0202 (the accent frame)
- Changes files: `crates/simurvan-cli/src/drives.rs` (the ask's `name`, `size`, `again`), `shell/services/DriveAsk.js` (new), `shell/bar/DriveAsk.qml` (new), `shell/services/Drives.qml`, `shell/shell.qml`; tests `crates/simurvan-cli/tests/drives_bus.rs`, `tests/shell_logic_test.sh`, `tests/drives_test.sh`

## Context

ADR 0316 asks the shell for an encrypted drive's passphrase, but nothing
drew the question. The design chosen (Saman, 2026-12-25, the render):
one card, "A drive is locked", the drive by its name and size, a line on
what it is or that the passphrase did not open it, the passphrase field,
Unlock and Leave locked.

A person knows a stick by its maker and size ("SanDisk Ultra · 31 GB"),
not by `/dev/sdc1`, and an encrypted container seldom has a label.

## Decision

1. **The watcher says what the card needs.** Each ask carries `name`,
   the drive's vendor and model as `UDisks2` gives them, padded spaces
   folded (`drives::drive_name`), empty when no drive is named; `size`,
   the drive's size in bytes, else the block's; and `again`, true only
   when the ask follows a passphrase this drive just refused: an Unlock
   that ended in `UDisks2`'s own `Error.Failed` (cryptsetup's "No key
   available"), and only while the drive read for the new ask is the one
   that refused (`same_drive`). Not being allowed (`NotAuthorized…`), a
   cancel or no answer asks again with `again: false`, and so does a
   drive swapped in at the path during the retry (review on #377). All of it is
   read from the one `GetManagedObjects` the look already makes: no
   second call.
2. **The card** (`DriveAsk.qml`) shows the oldest drive waiting, on the
   screen in use, beside the bar at the middle of its edge, whichever
   edge it is on (`DriveAsk.place`: only that edge anchored, the bar's
   thickness and 12 px clear of it; Greptile on #377): clear of the
   notifications' corner and of the panels. Its words are `DriveAsk.js`
   (pure): the name, else the label, else the device's last part; the
   size in powers of 1000 as the box says it (31 GB, 2 TB, 1.5 TB); "That
   passphrase did not open it. Try again." after a refusal; "1 more drive
   is waiting" when there are more. Two drives waiting that read the same
   (one model and size, or two locked parts of one drive) each add their
   label and device, so the passphrase is typed for the drive meant. A
   button answers the question its press began on (`DriveAsk.target`),
   never one that took its place under a held pointer; a key answers the
   one shown (review on #377).
3. **The keyboard only once it is clicked** (`OnDemand`): a drive plugged
   in while the person types elsewhere never takes the words typed.
   Enter unlocks, Esc leaves it locked, Ctrl+H shows the passphrase. The
   field is emptied the moment the passphrase is sent and whenever the
   question changes; the passphrase is not kept by the shell (ADR 0316).
4. No right-to-left variant (Saman, 2026-12-25).

## Tests

`drives_bus.rs`: the stand-in UDisks2 now has a drive (" SanDisk",
"Ultra  ", 30 752 000 000 bytes): the first ask says "SanDisk Ultra", that
size and `again: false`; after a wrong passphrase `again: true`; a stick
with no drive named says no name, and asked afresh after being pulled
out it is `again: false`. These failed before the change. `drives.rs`:
`drive_name` (both, one, none). `tests/shell_logic_test.sh`: `DriveAsk.js`
(the name's fallbacks, sizes, the two lines, the count of the rest).
`tests/drives_test.sh`: source-text checks of the QML and Rust (the card
is in the shell, its focus, its field emptied, its answers through
`Drives`); they read the files and click nothing, so a check can pass
with its behaviour broken at run time. The card's behaviour is the pure
`DriveAsk.js`, checked in `tests/shell_logic_test.sh`.
Previews at scale 1 and 2, dark and light, the refused passphrase and
two drives waiting, with a stand-in watcher.

Not checked: a real encrypted stick; clicking the card and typing in a
real session (the headless preview has no pointer); two screens.
