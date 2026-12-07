# 0067. A damaged hardware-plan record is kept aside and made again at boot

- Status: accepted (2026-12-07, Saman); bug fix found by the 2026-12-06 code audit (CR-06)
- Date: 2026-12-07
- Amends: decision 1 of [0046](0046-every-boot-looks-again.md) (the boot check never fails: `ExecStart=-`, exit 0 with `--apply` on any problem)

## Context

`/var/lib/simurvan/hardware-plan.json` is the install's hardware decision
(ADR 0042) and the queue the boot check adds new hardware to (ADR 0046).
Since #158 it is written whole (synced, renamed, directory synced), but a
record damaged before that, or by a disk fault, a full disk or a hand
edit, stayed damaged for good: every boot's `hardware check --apply` said
"is damaged … nothing changed" in the journal and exited 0 under
`ExecStart=-`, so new hardware was never recorded and never got its
driver, and only `simurvan doctor` said so. Nothing could repair it short
of a reinstall.

## Decision

1. **Kept, never thrown away.** At boot (`--apply`), a record that does
   not parse is first written whole beside itself as
   `hardware-plan.json.damaged`. When one is already kept there, the new
   one is `hardware-plan.json.damaged-<seconds since 1970>`; a kept record
   is never overwritten. If it cannot be kept, nothing is made again.
2. **Made again from this machine.** The record is then written whole
   (synced, renamed, directory synced) from the plan made now by the same
   table and matcher, with pacman's local database as what is there: a row
   whose packages are all installed is `applied`; a row with a package
   missing is `pending` and `later`, so `simurvan-hardware-later` installs
   it at the first boot with a network through `simurvan update --add`
   (ADR 0045), and its timer is started; a row of Simurvan's own
   repository is `pending`, as at the install. Its `source` is `rebuilt`
   (not an install: it added nothing), and its one `fallback` line says it
   was damaged, how, and the name it is kept under. Until the new record
   is in place the damaged one stays, so a power cut in between makes the
   next boot try again.
3. **Said, not silent.** That boot's `hardware check --apply` exits 1 and
   the unit has no leading `-`, so `systemctl --failed` lists
   `simurvan-hardware-check.service` for that boot. It is still not ordered
   before the login screen and nothing requires it: it never holds up or
   fails a boot. Every other problem with `--apply` still exits 0, as ADR
   0046 decided. The next boot reads the new record like any other.
4. **doctor says it.** While a `hardware-plan.json.damaged*` is kept,
   doctor's `hardware` check is a warning that names it, says nothing is
   lost (what is not installed installs at the first boot with a network)
   and how to remove the kept copy once read.
5. **By hand, nothing is written.** `simurvan hardware check` without
   `--apply` on a damaged record exits 1, writes nothing, and says that
   `sudo simurvan hardware check --apply` makes it again, as the next boot
   does.

## Consequences

- `hardware_install::Source` gains `Rebuilt` (`"rebuilt"` in the record).
  No reader of the record reads `source`; the record's `format` stays 4.
- What the original install recorded and a rebuild cannot know is not in
  the new record: which packages came from the medium's driver cache
  (`cached`), and the command line and module file as written
  (`kernel_cmdline`, `modprobe_file`); the kept copy holds what survived.
  The state facts (ADR 0029) read the applied rows' `cmdline` and
  `modprobe`, which are made again from the table.
- Tests: `hardware_boot::tests::a_rebuilt_record_holds_what_is_installed_and_queues_the_rest`;
  the CLI's `a_damaged_hardware_record_is_kept_and_made_again_at_boot`
  (by hand nothing written; at boot kept, made again, exit 1, a second
  damaged record kept beside the first, the next boot quiet); doctor's
  `a_record_made_again_at_boot_is_said_with_the_damaged_one_kept`;
  `tests/hardware_later_test.sh` checks the unit has no leading `-` and
  nothing requires it. The CLI and doctor tests fail on the code before
  this ADR.

## Rollback

Reverting the code brings back a damaged record that stays damaged. A
record made under this ADR is a valid format-4 record and stays usable;
kept `.damaged` copies can be removed by hand.
