# ADR 0397: The shell keeps its heap small

- Status: proposed
- Date: 2026-12-31
- Measured by: ADR 0396 (memory at idle in the login bench).

## Context

Quickshell links jemalloc (its distribution package depends on
libjemalloc.so). jemalloc's defaults, four arenas a CPU, a 10 s decay
before freed pages go back, and extents backed by huge pages, keep heap
the shell no longer uses resident: memory at idle that buys nothing.
Quickshell's file watcher also runs, though the installed shell never
reloads its files by itself (ADR 0351).

## Decision

`client-env --shell CMD` (one home for the shell's environment) runs the
desktop shell with the machine's client environment plus:

- `MALLOC_CONF=narenas:2,tcache_max:4096,background_thread:true,dirty_decay_ms:1000,muzzy_decay_ms:0,thp:never`,
  unless a `MALLOC_CONF` is already set (even empty), in the environment
  or in the machine's `/etc/simurvan/client.env`, which wins;
- `QS_DISABLE_FILE_WATCHER=1`, `QS_NO_RELOAD_POPUP=1`.

Every start of the shell uses it: Hyprland's autostart, the shell watch
(`bin/shell-watch`), and `simurvan restart shell`. The apps the shell
starts never inherit these: `simurvan defaults launch/open` removes each
of the three variables that holds exactly the shell's value (a value the
person set stays). The allocator line lives in `client-env` and as
`SHELL_MALLOC_CONF` in `defaults.rs`; a test keeps them equal.

## Consequences

The shell returns freed heap within about a second, with fewer arenas to
fragment. Whether this lowers memory at idle on our desktop, and by how
much, is read from the login bench (`idle_shell_mb`, before and after);
the change stays only if the bench shows it.

## Tests

- `tests/client_env_test.sh`: `--shell` sets the three, with the machine's
  set; a set or empty `MALLOC_CONF` wins; a plain start gets none of them;
  `--shell` with no command is a usage error; the allocator line equal in
  `client-env` and `defaults.rs`; the shell watch and `simurvan restart
  shell` start the shell with `--shell` (13 failed before).
- `tests/hypr_lua_check.py`: the autostart line.
- `simurvan-cli`: `an_app_never_inherits_the_shells_own_settings`.
