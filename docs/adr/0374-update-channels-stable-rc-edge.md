# ADR 0374: Update channels: Stable, Release candidate and Edge, one way to update

- Status: proposed (2026-12-30; Saman: "stable, rc and edge, tied to the OS versions; rc is a version I declare, stable the same bytes when I release it, edge every merge to main"; "no extra words on the rows, each its own icon, Enter opens the box"; "remove what the update no longer needs: the system updates this way"; "very stable, reliable, better than the other system")
- Date: 2026-12-30
- Builds on: ADR 0004 (channels), ADR 0012 (the pinned Arch snapshot), ADR 0013 (stable by promotion), ADR 0020 (the mirror), ADR 0043 (simurvan-nonfree), ADR 0210 and 0338 (the Updates panel), ADR 0240 (the machine's repo.conf), ADR 0340 (System's lists)
- Changes: `crates/simurvan-cli/src/channel.rs` (new), `crates/simurvan-cli/src/main.rs` (`simurvan channel`, `simurvan update --channel`), `crates/simurvan-config/src/{model,validate}.rs`, `config/system.example.toml`, `docs/CONFIG.md`, `shell/services/Channel.qml` and `ChannelLogic.js` (new), `shell/services/Updates.qml`, `shell/services/MenuText.js`, `shell/launcher/channel/` (new page), `shell/launcher/Launcher.qml`, `shell/launcher/system/{SystemLists.js,SysListView.qml}`, `shell/components/Icons.js`, `system/usr/share/simurvan/actions.json`, `tests/shell_logic_test.sh`

## Context

ADR 0004 named three channels, nightly, testing and stable. Only two were
ever served: `testing`, which every merge to main reaches (the Packages
workflow), and `stable`, the files `packaging/channels/stable.lock` names,
cut from testing every Monday and published after a 7-day soak (ADR 0013).
Nightly was never built. A machine's channel was the `[simurvan]` section
of `/etc/pacman.conf`, written by `pacman-repo` from `REPO_CHANNEL`; the
config's `update.channel` was validated and read by nothing; no page of
the desktop said which channel a machine followed, let alone changed it.
A version a person could name (0.2.0-rc.1) was nowhere in the update: the
weekly cut took whatever testing held that Monday.

The other systems that offer channels switch with a full refresh that
allows downgrades (`pacman -Syyuu`) and copy a whole pacman.conf over the
machine's, with no undo if the switch stops half way.

## Decision

1. **Three channels, named for what they give.** Stable serves what Saman
   released; Release candidate (`rc`) the version he named as the next
   one (0.2.0-rc.1, -rc.2 …); Edge every merge to main. Edge is the
   `testing` release as it is today, so nothing moves for machines on it;
   `testing` and the old `nightly` read as Edge everywhere a channel is
   read. A release candidate and its release are the same files: Stable
   is published from the candidate's lock, never built again.
2. **One place holds the choice:** `REPO_CHANNEL` in the machine's
   `/etc/simurvan/repo.conf` (ADR 0240), over the packaged one, exactly
   what `pacman-repo` already reads. `simurvan channel` says the channel
   and the version here (`--json` for the shell); `simurvan channel set
   NAME` (root) writes the line, has `pacman-repo` write the section, and
   reads every database again with `pacman -Syy` (a plain `-y` keeps a
   newer database when the new channel's is older, as when going back to
   Stable); a refused section (a -nonfree package the channel lacks, ADR
   0043) puts the line back and says why. `simurvan update --channel
   NAME` does both under one password.
3. **Never older.** The update is pacman's `-Su`, which never installs an
   older version, so choosing a channel behind the machine (Edge or a
   candidate back to Stable) keeps what is installed and moves on when
   that channel reaches it. `simurvan channel peek NAME` reads the
   channel's database before anything changes and says `newer`, `same`
   or `older` against the `simurvan` installed, with both versions; a
   channel with nothing published (no candidate between releases) says
   so rather than failing.
4. **The menu: Settings → Updates → Channel.** A page of three rows, each
   its own icon (a shield, a flask, a bolt; drawn for Simurvan) and its
   name, the one followed ticked; nothing else on the rows. Enter opens
   the channel's box under its row: the version it serves and what
   choosing it does here. Newer: Switch and update, one password, the
   Updates panel showing the update with its snapshot, health check and
   undo (ADR 0210, 0338). Behind: Switch only, saying that nothing is
   taken back and when the machine moves on. Same: Switch. The Updates
   list's Channel row names the channel followed.
5. **What the update no longer needs goes.** `update.channel` in
   system.toml is not read (stable, rc or edge; the warning names where
   the channel is chosen); nightly is gone. The weekly automatic cut and
   the 7-day soak (ADR 0013) give way to the candidate Saman names and
   the release he makes, in a second change to the Promote workflow and
   the repository's releases (an `rc` release, its aarch64 and mirror
   twins, `rc.lock`) that publishing needs his go-ahead for. Until that
   lands, Release candidate says it has nothing published.

## Consequences

- A person sees and changes the channel in the menu, and always knows the
  version a choice brings before it changes anything.
- Moving to a safer channel never breaks a machine: no downgrade, no
  partial rewind, and an update still runs between snapshots.
- A machine whose `[simurvan]` reads a release no channel names (a local
  test repository) shows no tick; choosing one writes the line.
