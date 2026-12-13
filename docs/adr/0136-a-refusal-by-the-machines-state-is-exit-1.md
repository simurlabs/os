# 0136. A refusal by the machine's state is exit 1, not a usage error

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-13
- Audit fix RC-15 (low). Builds on [0131](0131-an-update-never-stops-for-what-cannot-stop-the-boot.md) (exit 4); amends how docs/CLI.md defines exit 1 and 2.

## Context

`simurvan` gave exit 2 for every `Error::Busy` (another update or pacman
running), `Error::Layout` (the root is not `@`, the EFI partition is
read-only or not mounted) and `Error::NoSpace` (too little room on `/` or
the EFI partition). docs/CLI.md defines 2 as a usage error, the code clap
itself returns for a wrong argument. A script, a unit or the ISO E2E
could not tell "try again later, nothing changed" from "the command was
called wrong", and `display-fallback` and `display-retry` answered a
missing `sudo` with 1 while every other root command answers it with 2.
Three hints told the person to run `sudo simurvan rollback`, which
rollback refuses: it needs a number, `--list` or `--factory`.

## Decision

1. **Exit 2 is how the command was called**: a wrong argument
   (`Error::Invalid`, clap) and a missing `sudo` (`Error::NotRoot`), for
   every command, `machine display-fallback` and `display-retry`
   included.
2. **Exit 1 is a refusal by the machine's state** as well as a failed
   check: `Busy`, `Layout` and `NoSpace` change nothing, and their message
   says what to do before running the command again. No new code: 1
   already means "nothing was changed", and a refusal is that.
3. Exit 3 (I/O) and 4 (done, part skipped, ADR 0131) are unchanged.
4. **Every hint is a command that runs as written**: a rollback hint is
   `sudo simurvan rollback --list` (then a number), never the bare word.

## Consequences

- A script reads 2 as "fix the call" and 1 as "the machine said no or a
  check failed; read the message". The services that wait on a held
  update lock (`apps-online`, `login-fallback`) match the busy line's
  words, not its code, and are unchanged.
- The ISO E2E's refusal checks (a second update, pacman's lock, a full,
  read-only or unmounted EFI partition) expect exit 1; a Limine config
  that sets `default_entry` is `Invalid` and stays 2, as does an update
  without root.
- Tests: `sys_cmds::tests::a_refusal_by_the_machines_state_is_not_a_usage_error`,
  `every_rollback_hint_is_a_command_that_runs`.
