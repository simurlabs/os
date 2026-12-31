# ADR 0393: When memory runs short, an app goes, never the desktop

- Status: proposed
- Date: 2026-12-31
- Follows: ADR 0390 (zram, swap and memory settings), which left this
  part to its own ADR.

## Context

Hyprland, the shell and every app the menu or a key started shared the
login session's scope. When memory ran short, the kernel reclaimed from
all of them alike and nothing chose what to stop: the desktop froze
together with the app that ate the memory, and the kernel's OOM killer
came late, if at all (zram keeps swap from running out until it is full).

## Decision

1. **Every app runs in a scope of its own under the person's
   `app.slice`.** The menu starts every app through
   `simurvan defaults launch` (one start path; terminal apps still open in
   the chosen terminal, ADR 0259), and `simurvan defaults launch/open`
   wraps the command in `systemd-run --user --scope --slice=app.slice
   --collect --quiet --unit=app-simurvan-<program>-<pid>`. The keys'
   `bin/open-app` does the same. Neither scopes twice (a process already
   in `app.slice` starts as it is) and neither scopes without the
   person's service manager (no `$XDG_RUNTIME_DIR/systemd/private`, or no
   `systemd-run`): then the app starts as before.
2. **systemd-oomd is enabled** (`baseline.conf`) and set in
   `/usr/lib/systemd/oomd.conf.d/simurvan.conf`: swap 90% used, or memory
   pressure over 50% for 20 s. `-.slice` sets `ManagedOOMSwap=kill`; the
   person's `app.slice` sets `ManagedOOMMemoryPressure=kill` at 50%. It
   stops the app scope under most strain, one at a time.
3. **The login session is protected.** `session-.scope` sets
   `MemoryLow=512M` and `ManagedOOMPreference=avoid`; `user.slice` and
   `user-.slice` set `MemoryLow=512M` so the protection reaches it
   (memory.low protects only as far as each parent passes it down).
   Low, not Min: kept while there is memory to take elsewhere, never a
   hard reservation that could starve the machine. No other unit is
   avoided.

## Consequences

Under pressure the app using memory is stopped and the desktop keeps
answering. An app's scope shows in `systemctl --user status`, and
`oomctl` shows what is watched. Apps that other apps start (a link opened
from a chat) run in the scope of the app that started them.

## Tests

- `tests/memory_pressure_test.sh`: the oomd, slice and session settings,
  the baseline line, the menu's one start path, and `bin/open-app` with a
  stand-in `systemd-run`: scoped with its own command after `--`, never a
  second scope, unscoped without a service manager.
- `simurvan-cli` unit tests: the `systemd-run` argv and unit name, and when
  a scope is wanted.
- ISO E2E (dual guest): systemd-oomd active and `-.slice` watched for swap
  on the installed machine.
