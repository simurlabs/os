# 0096. Root reads only the machine's system.toml, and a person's file never stops it

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix RC-1 (high), approved by Saman 2026-12-12. Changes what the
  CR-01 fix (CHANGELOG, "a boot-time update deleted the snapshots the user
  asked to keep"; it had no ADR) decided for root's services. Builds on
  [0028](0028-one-home-for-simurvan-files.md) (`/etc/simurvan` is the
  machine's layer) and [0064](0064-appearance-theme-is-the-theme.md)
  (an unknown theme is a validation error).

## Context

`simurvan update` takes two settings from system.toml:
`update.snapshot_before_update` and `update.keep_snapshots` (snapper's
`NUMBER_LIMIT`, which deletes older snapshots). Root runs it without a
person behind it: `simurvan-hardware-later` (`--state-only`, `--add`),
apps-online, and the display fallback and its retry
(`simurvan machine display-fallback`).

The CR-01 fix made such a run read the system.toml of every account from
uid 1000 (`sys_cmds.rs` `config_paths`, `people_homes`), keep the most any
of them asked for, and stop on any file that did not load:

```rust
.map(|h| simurvan_config::user_path(h)).filter(|p| p.exists())   // sys_cmds.rs:63-67
Err(e) => { eprintln!("error: {e}"); ... return Err(ExitCode::from(EXIT_USAGE)) } // :99-101
```

So root read files it does not own, as root:

- any person's typo (`theme = "chinni"`) stopped every root repair: the
  display fallback was recorded but never reached the boot entries, and
  hardware-later never installed the driver it waited for;
- `exists()` and `read_to_string` follow links: a `system.toml` linked to
  a FIFO hung the unit for good, and one linked to a root-only file had
  root print toml's error, which quotes the offending source line (the
  first line of `/etc/shadow`), into the journal;
- any person could raise the machine's retention (`keep_snapshots = 100`)
  or turn the pre-update snapshot off for everyone's root runs.

Under `sudo` the invoking person's file was read the same way: links
followed, no owner check, no size limit, and its error printed with the
source line.

## Decision

1. **One file per run.** `simurvan update` obeys exactly one system.toml,
   chosen in this order: `--file` when given; under `sudo` (a `SUDO_USER`
   that is not `root` and is in `/etc/passwd`), that person's; as root with
   no person behind it (no `SUDO_USER`, or `root`, as with `sudo -i`), the
   machine's own, **`/etc/simurvan/system.toml`**; otherwise (not root, no
   sudo) the caller's own (`$XDG_CONFIG_HOME`, `~/.config`). Root never
   reads a person's file unless that person ran the command through sudo.
   Nothing is merged across people any more.
2. **A file read for someone else is opened safely**
   (`simurvan_config::load_owned`): its last component with `O_NOFOLLOW`
   (a link is refused, never followed; amended by
   [0149](0149-a-persons-own-dotfile-link-is-read-under-sudo.md): a
   chain of the owner's own links to the owner's regular file is read) and `O_NONBLOCK` (a FIFO never
   blocks the open), then it must be a regular file, owned by the account
   it is read for (the sudo person's uid from `/etc/passwd`; root, uid 0,
   for the machine's file), and at most 256 KiB (`MAX_BYTES`), checked
   before and while reading. A link in a directory above it leads to a
   file the owner check refuses unless it is that person's own.
3. **A file that cannot be used never stops the run.** It is a warning and
   the safe settings: a snapshot before the update, and the retention the
   machine has now (snapper's `NUMBER_LIMIT` is not set; `cleanup number`
   runs to the limit it already has). This is the same as root's services
   with no machine file. So nothing a person writes can block a repair,
   turn snapshots off, or delete snapshots.
4. **A refusal never quotes the file.** The warning names the file and
   what is wrong in Simurvan's own words: a symbolic link, not a regular
   file, the uid it belongs to, too large, not UTF-8, "line N is not valid
   system.toml", or "N setting(s) are not valid". No toml source line and
   no value from the file; `simurvan config check`, run by its owner,
   gives the details.
5. **What the caller names, or owns, is read as before.** `--file` and the
   caller's own file (not root, no sudo) are read with the caller's own
   rights; one that does not load stops the update with the error, as
   before. A missing file gives the documented defaults, as before, except
   for root's services (decision 3).
6. **Retention can be left alone.** `update::Options::keep_snapshots` is
   `Option<u32>`; `None` keeps snapper's limit (`snapper::prune(.., None)`
   runs only `cleanup number`). That keeps CR-01 fixed without reading
   anyone's file: a boot-time update no longer resets the limit to 10.

## Consequences

- An admin who wants root's services to use other settings writes
  `/etc/simurvan/system.toml` (root-owned, a regular file, not a link; the
  same format, checked with `sudo simurvan config check --file
  /etc/simurvan/system.toml`). Nothing creates it; without it root's runs
  take a snapshot and keep the machine's retention.
- A person who turned `snapshot_before_update` off gets snapshots in
  root's runs anyway (the safe side), and their own sudo updates follow
  their file.
- Under `sudo`, a file with a typo no longer stops the update: it warns
  and updates with a snapshot. `simurvan config check` still refuses it.
- Proven by `sys_cmds::tests` (`a_root_service_reads_only_the_machine_file`,
  `a_link_to_another_file_is_not_followed`, `a_fifo_does_not_hang_root`,
  `a_file_of_another_owner_is_not_used`, `an_oversized_file_is_not_read`,
  `a_malformed_file_warns_and_never_stops_the_run`,
  `under_sudo_the_persons_own_file_is_obeyed`,
  `a_named_file_is_read_as_before`), `simurvan-config`'s
  `load_owned_reads_only_a_small_regular_file_of_its_owner`,
  `snapper::tests::prune_without_a_limit_only_cleans_up` and
  `update::tests::an_update_with_no_retention_asked_keeps_snappers_limit`.
  The same scenarios against the old code fail (audit/proof/RC-1.txt).
- Omarchy (omacom/omarchy) has no root service that reads per-user
  configuration; nothing was compared or taken.
