# 0103. Simurvan prunes its own snapshots, counted by update

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix SY-14 (low). Builds on [0006](0006-snapshot-before-change.md) (snapshot before every system change) and [0096](0096-root-reads-only-the-machines-system-toml.md) (root reads only the machine's system.toml); replaces how 0096 decision 3 and 6 describe retention (snapper's `NUMBER_LIMIT`).

## Context

`update.keep_snapshots` was applied by writing it into snapper's own
config on every kept update: `snapper set-config NUMBER_LIMIT=<keep>
NUMBER_LIMIT_IMPORTANT=<keep>`, then `snapper cleanup number`. That
rewrote `/etc/snapper/configs/root` for good, so an admin's limits were
lost after the first update, and they also bounded the snapshots others
take (snap-pac's, by hand). And it counted snapshots, not updates: every
update is a pre and a post snapshot, both `important=yes`, so
`keep_snapshots = 2` kept one update, and the code raised any smaller
value to 2 to keep the update that had just finished.

Update snapshots were created with snapper's `number` cleanup algorithm,
so snapper's cleanup timer (enabled at install) deleted them by whatever
limits the config held: once the config is no longer written, those are
the admin's (snapper's default `NUMBER_LIMIT_IMPORTANT` is 10, five
updates), not `keep_snapshots`.

## Decision

1. **`update.keep_snapshots` counts updates.** An update is the pre and
   post snapshot `simurvan update` takes (`simurvan update`, its post
   possibly `simurvan update (interrupted)`), with the other pairs
   simurvan took since the update before it (`simurvan update: newer
   Arch snapshot`, `simurvan boot migrate: install limine`). The range
   stays 1–100.
2. **Simurvan's pairs have no cleanup algorithm.** snapper's number
   cleanup never touches them; their lifetime is `keep_snapshots`.
3. **Simurvan deletes them itself, by number.** After a kept update,
   `snapper list` gives the pre snapshots of updates; the newest
   `keep_snapshots` (at least one, the update just finished) stay. Every
   snapshot simurvan took (description starting `simurvan `) whose pre
   is at or below the pre of the newest update not kept is deleted with
   one `snapper delete`. snapper numbers snapshots in the order it takes
   them, so the pairs taken just before a kept update stay with it.
4. **snapper's config is never written.** `snapper cleanup number` still
   runs after the deletion, to the limits the admin set, for the
   snapshots others take.
5. **No retention asked for (ADR 0096 decision 6, `None`) deletes none of
   simurvan's snapshots**; snapper only cleans up to its own limits, as
   before. The next update that asks for a retention prunes them.

## Consequences

- An admin's `NUMBER_LIMIT`s in `/etc/snapper/configs/root` are kept.
  Machines updated before this change keep the values the old code wrote
  (`keep_snapshots`, 10 by default); nothing can tell those from an
  admin's, so they are left as they are.
- `keep_snapshots = 10` keeps ten updates, twenty or more snapshots,
  where it kept five before.
- Update snapshots taken before this change still carry the `number`
  algorithm; snapper's own cleanup may delete them by its limits, and
  simurvan's pruning counts them as updates too.
- Tests: `snapper::tests::prune_keeps_the_newest_updates_and_leaves_snappers_limits_alone`
  and `update::tests::an_update_keeps_the_snapshots_of_as_many_updates_as_keep_snapshots_names`
  (each failed before: the first call was `set-config`).
