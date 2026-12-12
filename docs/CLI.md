# simurvan CLI

## Exit codes (stable interface)

| Code | Meaning |
|---|---|
| 0 | success (warnings allowed) |
| 1 | a check or validation failed; nothing was changed |
| 2 | usage error |
| 3 | I/O error (missing file, permission) |
| 4 | done and kept, with part of it skipped and tried again later: `simurvan update` whose state fact could not be brought (ADR 0131; none of them can stop the next boot) |

A reader that closes stdout early (`simurvan state | head -1`, `| grep -q`) is not an error: the command finishes its work and exits as it would have. Any other failed write of a command's output (a full disk behind a redirect) is exit 3; a failed write of a report on work done (an update, a rollback) is a warning on stderr and leaves the exit to the work.

## Commands

| Command | Since | Changes the system? |
|---|---|---|
| `simurvan doctor` | 0.0.1 | never |
| `simurvan config path [--file F]` | 0.0.1 | never; under `sudo`, the invoking user's file (`SUDO_USER`), as `doctor` |
| `simurvan config check [--file F]` | 0.0.1 | never; under `sudo`, the invoking user's file (`SUDO_USER`), as `doctor` |
| `simurvan config get KEY [--file F]` | Unreleased | never; prints one key (`appearance.reduced_motion`) as a script reads it: a string as it is, a number, `true`/`false`, a list or table as JSON, an unset key (`system.timezone`) as an empty line. No file: the default. A file that is not valid: nothing printed, exit 1; a key system.toml does not have: exit 2. The file as `config check` finds it. The session and the login screen read reduced motion with it (ADR 0135) |
| `simurvan config init [--file F] [--force]` | 0.0.1 | writes the config file only; atomic; `--force` keeps `.bak`; `$HOME`'s file, also under `sudo` (never a root-owned file in someone's home) |
| `simurvan theme list` | Unreleased | never |
| `simurvan theme check` | Unreleased | never; exit 1 if a built-in theme fails WCAG AA |
| `simurvan theme render <hyprland\|foot\|fuzzel\|mako\|hyprlock\|quickshell> [--theme T] [--output F]` | Unreleased | writes F only; atomic, no backup (generated file); without `--theme`, `appearance.theme` from system.toml (ADR 0064) |
| `simurvan theme apply [--theme T] [--force]` | Unreleased | writes the six generated theme files in `~/.config` only where the theme's text for them changed since simurvan last wrote them (record: `~/.local/state/simurvan/theme-applied`); a file changed since is kept as `.bak` when written; `--force` writes every file that differs. Run at each login by the session (ADR 0080) and by `setup-user`. Nothing written on an unknown theme or an invalid system.toml (exit 1) |
| `simurvan status [--watch] [--interval S] [--helper-interval S]` | Unreleased | never; JSON. `--watch` reads files every `S` (2) seconds and starts helper programs only every `--helper-interval` (30) seconds |
| `simurvan wifi <list [--rescan]\|connect SSID [--password-stdin]\|disconnect\|forget SSID\|on\|off>` | Unreleased | yes; a password only ever on stdin. `connect --password-stdin` needs `$XDG_RUNTIME_DIR` (the password goes to NetworkManager through a 0600 file there): without it (`sudo`, SSH, a root unit) exit 2 before anything is changed |
| `simurvan brightness <N\|+N\|-N>`, `--dim N`, `--restore` | Unreleased | yes; one backlight device (firmware > platform > raw), never below 5% |
| `simurvan power-profile <power-saver\|balanced\|performance>` | Unreleased | yes |
| `simurvan dnd <on\|off>`, `simurvan night-light <on\|off>` | Unreleased | yes |
| `simurvan project list [--file F]` | Unreleased | never; JSON, `~/` expanded |
| `simurvan update [--dry-run] [-y] [--file F] [--add PKG... \| --state-only]` | Unreleased | yes, between a snapper pre/post pair; undone automatically on failure; needs root (not for `--dry-run`). Its settings come from one system.toml (ADR 0096): `--file`, the sudo person's, or for root with no person behind it only `/etc/simurvan/system.toml`; a person's or the machine's file that cannot be used warns and the update goes on with a snapshot and the machine's retention. `--add` installs the named packages on the machine's current Arch snapshot and upgrades nothing else; refused while an installed package has an upgrade. It also brings the machine's state facts up to date (ADR 0029), inside the same snapshot pair. `--state-only` brings only the state facts up to date, with the same pair, health check and undo and no pacman at all (no network needed; `Everything is up to date.` and no snapshot when every fact holds; refused with snapshots off): `simurvan-hardware-later` runs it for a hardware row with nothing to install. A state fact that cannot stop the next boot (`cmdline` with only Simurvan's own parameters missing, `fstrim`, `fallback`) and cannot be brought is left exactly as it was, the update is kept, the fact is written down in `/var/lib/simurvan/update/pending-facts` and the exit is 4; a critical one (`display`, `modprobe`, `services`, a hardware row's kernel parameter) still undoes the update (ADR 0131). Before the snapshot it refuses a Limine config that would break the next boot: one that sets `default_entry` or `remember_last_entry`, one whose `simurvan` entry has no `root=`, and a Limine binary with an enrolled config checksum. `--retry-pending` (at boot, `simurvan-state-retry.service`) is `--state-only` for the skipped facts, once each one's wait since its last failure (15 minutes, doubling, at most a day) is over; nothing when none is due |
| `simurvan state [--check]` | Unreleased | never; each state fact (ADR 0029: `cmdline`, `fstrim`, `modprobe`, `services`, `fallback`): holds, next update, kept (the admin's), or reboot; a fact an update skipped has a `skipped` line with how often and its last error (ADR 0131). `modprobe` and `services` are the hardware rows' module lines and services, so a row installed after the install (ADR 0045, 0046) is applied as the install applies it. `--check` exits 1 when one needs an update or a reboot |
| `simurvan hardware plan [--json]` | Unreleased | never; what this machine's hardware needs by the hardware table (ADR 0042): packages (`nonfree` lines: from `[simurvan-nonfree]`, ADR 0043), kernel arguments, module options, services, the GPU the desktop runs on, and each row that fired with what made it fire. Nothing installs it yet |
| `simurvan hardware check [--apply]` | Unreleased | never without `--apply`; the plan made now against what the install recorded (ADR 0046): new hardware since the install, what it needs, and rows that no longer fire. `--apply` (at every boot, `simurvan-hardware-check.service`; needs root) adds the new rows to the record for `simurvan-hardware-later`, which installs them through `simurvan update --add` at the first boot with a network (a row with nothing to install: its settings at once through `simurvan update --state-only`); it installs nothing itself, and exits 0 on any problem but one: a damaged record (ADR 0067) is kept as `hardware-plan.json.damaged` (or `.damaged-<seconds>` when one is kept already), made again from the hardware found and the packages installed (what is not installed waits for the first boot with a network), and the exit is 1, so the unit shows failed and `doctor` warns. Without `--apply` a damaged record is exit 1 and nothing is written |
| `simurvan boot config` | Unreleased | yes, the Limine config on the EFI partition; needs root. Writes the menu again with the other systems found now (ADR 0023). An edit made in `limine.conf` by hand is first kept in `/etc/simurvan/boot/limine.d/90-edited-in-limine-conf.conf` and said; the admin's options and entries in `/etc/simurvan/boot/limine.d/*.conf` are written into every config Simurvan writes, an option Simurvan also writes as the admin's in place of Simurvan's (ADR 0131) |
| `simurvan boot reset OPTION` | Unreleased | yes, `/etc/simurvan/boot/limine.d/` and the Limine config; needs root. Takes OPTION's lines out of every drop-in, so Simurvan's value (or Limine's default) applies again; exit 1 when no drop-in sets it (ADR 0131) |
| `simurvan rollback N`, `simurvan rollback --list` | Unreleased | yes, from the next boot; the current root is kept; needs root |
| `simurvan apply [--dry-run]` | phase 2 | yes, snapshotted |

Commands that are not implemented are not shown. We do not ship stubs.
