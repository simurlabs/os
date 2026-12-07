# 0065. A swapped GPU's driver waits until the old driver is gone

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (IM-07)
- Date: 2026-12-06
- Amends: decision 2 of [0046](0046-every-boot-looks-again.md) (a new row is always recorded `pending`, `later`)

## Context

ADR 0046 decision 2 records every row that fires at boot and is not in
the install's record the way the install records a row left for later:
`pending`, `later`, its packages queued for `simurvan update --add` at the
first boot with a network. A row that no longer fires is only named; its
packages stay.

Some rows belong to an exclusive group: `nvidia-driver` allows one NVIDIA
driver per machine. When a Pascal card (installed with `nvidia-580xx` and
`nvidia-580xx-utils`) is replaced by a Turing one, the check found
`nvidia-turing-and-newer` new and queued `nvidia-open nvidia-utils`, while
the old row was only "gone". `nvidia-utils` conflicts with
`nvidia-580xx-utils`, and `update --add` only adds: the later transaction
failed at every boot with a network, or, had it gone through, left two
drivers that each blacklist nouveau. Nothing in the tree removes the old
driver.

## Decision

1. **A new row of an exclusive group waits while another row of that group
   is still installed.** When the record holds a row of the same exclusive
   group whose packages (`packages`, `nonfree`, `simurvan`) are still in
   pacman's local database, and those packages are not the new row's own,
   the new row is not recorded at all: no `pending`, no `later`, nothing
   queued. It is shown as a note naming the old row, the packages still
   installed, and the command that removes them. When pacman's local
   database lists nothing (it cannot be read; no running system has an
   empty one), whether the old packages are installed cannot be told: the
   new row waits the same way, its note saying so.
2. **Removing stays the person's.** The check never removes a driver: it
   runs before anyone has said yes, and a driver taken out without a
   working one in its place can leave the machine without a picture.
3. **Once the old packages are gone the row is new hardware like any
   other.** The next boot finds the row not in the record and nothing of
   its group installed, and records it as ADR 0046 decision 2 says.
4. **Every other row is unchanged.** Rows outside an exclusive group, and
   a group's row when nothing else of the group is installed, are recorded
   as before.
5. **A recorded row the table does not know is named, never skipped
   silently.** A row of the record whose id is not in the current table
   (renamed or dropped by a later table) has no group to compare, so it
   does not hold a new row of an exclusive group back, as before. The new
   row's note names each such row, its packages, and which of them are
   installed, and says to remove them first if one is another driver of
   the group.

## Consequences

- `hardware_boot::compare` takes pacman's installed names as a fourth
  argument; `simurvan hardware check` reads them once and uses them for
  the comparison and for what it prints.
- The swap is said at every boot until the old driver is removed, as a
  note; nothing is written to the record meanwhile, so the record never
  holds two rows of one exclusive group.
- Test (`hardware_boot.rs`): a Pascal install whose card is swapped for a
  Turing one, with the 580 packages installed, queues nothing of
  `nvidia-turing-and-newer` and names the 580 packages to remove. It fails
  on the code before this ADR. A second test: with an empty list of
  installed names the row waits too, and once the 580 packages are gone
  it is queued.
- Test for decision 5 (`hardware_boot.rs`): the Pascal record with its
  row renamed to an id the table does not know, the card swapped for a
  Turing one: the Turing row is queued as before and its note names the
  unknown row and the installed 580 packages. It fails on the code before
  decision 5.

## Rollback

Reverting the code brings back the queued conflicting driver. Nothing is
written by this decision that a revert would have to undo.
