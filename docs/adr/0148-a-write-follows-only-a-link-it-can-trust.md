# 0148. A write follows only a link it can trust

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: none. Narrows what the CLI's `write_atomic` (audit RC-4, PR #205)
  does with a symbolic link at the path it writes. Builds on
  [0096](0096-root-reads-only-the-machines-system-toml.md) (a privileged reader
  of system.toml).
- Audit RC-4 (medium), its follow-up: "write_atomic follows a final
  symlink in a shared directory".

## Context

`simurvan` writes files with `write_atomic` (`crates/simurvan-cli`): temp
file beside the target with `O_EXCL`, fsync, rename. A symbolic link at the
path is followed first, on purpose: a dotfile manager (stow, chezmoi) keeps
`~/.config/simurvan/system.toml` as a link into its repository, and the
new text must go to the link's target, not replace the link.

That follow had no rule. Run as root (`sudo simurvan config init --force`,
`simurvan machine report --output ...`, the theme writer) with a path in a
directory another account can write, such as `/tmp`, a link that account
planted there (`/tmp/x.conf -> /etc/shadow`) sends root's write to the file
it points at. The temp file and the rename are safe; the follow before them
is not.

The kernel already answers this question for `open(2)`: with
`fs.protected_symlinks = 1` (systemd's default, and Arch's) a link in a
sticky world-writable directory is followed only when the follower owns
it or the directory's owner owns it (`may_follow_link`, fs/namei.c).
`write_atomic` reads the link itself (`readlink`), so the kernel's rule
never runs.

## Decision

1. `follow_symlinks` checks every link it is about to follow, in the
   directory that holds it, by the kernel's rule, applied to every
   directory others can write (mode `& 0o022`), sticky or not: the link
   is followed only when it belongs to the directory's owner or to the
   process's effective uid. A directory only its owner can write follows
   every link, as before.
2. A link the rule refuses is an error (`PermissionDenied`) naming the link
   and this ADR; nothing is written. It is not silently replaced by a
   regular file: the person asked to write *through* that path.
3. The effective uid is read from `/proc/self/status` (`Uid:`, second
   field): the workspace forbids `unsafe`, and `geteuid` is an `unsafe`
   FFI call. When it cannot be read only the directory owner's links are
   followed.

## Consequences

- A stow or chezmoi link in `~/.config/simurvan` (a directory only its
  owner writes) is followed exactly as before.
- `sudo simurvan ... --output /tmp/name` where another account planted
  `/tmp/name` fails with a message instead of writing through the link.
- The test that a link planted at the *temp* name is not used now plants
  the name `create_temp` really tries first (`.<name>.tmp-<pid>-0`); it
  planted a name no write would ever use, so it could not fail.

## Checked

- `write_atomic_tests::the_protected_symlinks_rule` (the rule's table) and
  `a_link_another_account_planted_in_tmp_is_not_followed` (a real link in
  `/tmp`, seen from a follower that owns neither it nor `/tmp`). Both fail
  with the check in `follow_symlinks_as` taken out.
- `a_link_planted_at_the_temp_name_is_not_followed` fails with
  `create_new(true)` taken out of `create_temp`.
