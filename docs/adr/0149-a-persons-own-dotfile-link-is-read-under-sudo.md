# 0149. A person's own dotfile link is read under sudo

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0096](0096-root-reads-only-the-machines-system-toml.md),
  decision 2 ("a link is refused, never followed"). Everything else in
  0096 stands.
- Audit RC-1 (high), its follow-up: under `sudo`, a person whose
  `~/.config/simurvan/system.toml` is a link (stow, chezmoi, a dotfiles
  repository) got the safe settings and a warning instead of their own.

## Context

ADR 0096 made `simurvan_config::load_owned` open the file with
`O_NOFOLLOW` and refuse any link, because links let a person point root at
a FIFO (the unit hung) or at a root-only file (toml's error quoted its first
line into the journal). The owner check, the size limit and the
no-quoting rule close those holes by themselves; refusing every link also
refused the ordinary case, a person's own link to their own file.

## Decision

1. `load_owned(path, uid)` still opens `path` with `O_NOFOLLOW`. When that
   meets a link (`ELOOP`) it walks the chain, at most 40 links (the
   kernel's MAXSYMLINKS): every link on the way must belong to `uid`, or
   the file is refused ("a symbolic link not made by uid N").
2. The end of the chain is opened with `O_NOFOLLOW | O_NONBLOCK` and must
   be a regular file owned by `uid`, then every check of 0096 applies
   (size, UTF-8, valid toml, valid settings, nothing quoted).
3. A link whose end is missing, is not a regular file, or belongs to
   someone else gets one answer: "a symbolic link to no regular file of
   uid N". A person cannot use the refusal to learn whether a path only
   root can see exists, or what kind of file it is.
4. A link swapped between the walk and the open still reaches only a
   regular file `uid` owns: the open does not follow its last component
   and the owner check runs on the opened file.

## Consequences

- `sudo simurvan update` obeys a stow or chezmoi `system.toml` again.
- A link to `/etc/shadow`, a FIFO or a missing file is still a warning and
  the safe settings, and still quotes nothing.
- A link in a directory above the file is unchanged from 0096: it leads to
  a file the owner check refuses unless it is that person's own.

## Checked

- `sys_cmds::tests::a_persons_own_dotfile_link_is_obeyed_under_sudo` (a
  relative link through a second link, as stow makes it),
  `a_link_to_another_accounts_file_is_not_followed`,
  `a_dangling_link_says_what_a_foreign_one_says`, and `simurvan-config`'s
  `load_owned_reads_only_a_small_regular_file_of_its_owner`. With the link
  walk taken out (a link refused again), all three `sys_cmds` tests fail.
