# ADR 0396: Memory at idle, measured on every bench boot

- Status: proposed
- Date: 2026-12-31
- Follows: ADR 0394 (memory pressure measured on a real desktop).

## Context

Memory at idle is one of the numbers a speed claim needs, and nothing
measured it: changes meant to lower the desktop's memory (allocator
settings for the shell, fewer services) could not be shown to work.

## Decision

`tests/e2e/pressure.sh` reads, at idle (after the timed login, before its
app starts), three numbers and adds them to its line:

- `idle_shell_mb`: the shell's resident memory (VmRSS);
- `idle_hypr_mb`: Hyprland's resident memory;
- `idle_used_mb`: the machine's used memory (MemTotal less MemAvailable).

The login bench puts them in its table beside the login times, n boots per
side, with its noise interval, so two builds are compared on the same
runner. A process or file that cannot be read gives `-` (no row), never a
guess.

## Tests

`tests/bench_test.sh`: VmRSS in MB from a stand-in `/proc`, `-` for no
process or a gone one, used memory from a stand-in meminfo, the line
carrying the three keys, the stats naming the rows (6 failed before,
48/48 after).
