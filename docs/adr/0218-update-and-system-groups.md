# ADR 0218: Update and System in the menu, About and Date and time panels, the bar without Power

- Status: proposed (2026-12-17)
- Builds on: ADR 0195 (menu groups), ADR 0196 (keys from actions.json), ADR 0210 (the Updates panel), ADR 0217 (the menu, rebuilt)

## Context

Saman (2026-12-17) asked for the menu to carry what a person needs to keep
the system right (update it, set the time, restart what stopped working)
and what ends or describes the session, all working for real, not as
labels. The bar showed a Power cell all the time and an Updates cell even
with nothing to install; the menu had a footer of key hints and a Session
group beside the System entries.

## Decision

1. The menu's last two groups are Update and System; Session is folded into
   System.
   - Update: Simurvan update, Earlier systems (the Updates panel on its
     list of snapshots), Set the time from the network, Time zone, Change
     password, Restart Wi-Fi, Restart Bluetooth, Restart sound, Restart the
     desktop shell.
   - System: About, Health check, Lock, Sleep, Hibernate (only where logind
     says `CanHibernate` is yes), Log out, Restart, Restart into firmware
     setup (only on UEFI, and only where logind can), Shut down.
2. The Power panel stays, on SUPER+CTRL+Escape only; it is not a menu entry,
   since every button it holds is already in System. Log out, Restart, the
   firmware setup and Shut down open it with that button ready, so ending
   the session is always asked once more.
3. Every action runs `simurvan system <name>` (Rust,
   `crates/simurvan-cli/src/system_panel.rs`). It runs fixed programs with
   fixed arguments and never builds a shell command; a time zone is taken
   only when `timedatectl list-timezones` lists it. What needs root goes
   through the service that owns it (timedated, logind), which asks
   polkit. Each action says in one line what it did, or what to do
   instead. No new shell scripts.
4. About (SUPER+CTRL+O) shows the computer as a person knows it (maker and
   model, processor, memory, graphics, disk, boot mode, firmware version)
   and the system (version, kernel, uptime). Placeholder firmware strings
   are left out. Date and time (SUPER+CTRL+T) shows the zone, whether the
   clock follows the network, and a searchable list of zones.
5. The bar loses its Power cell. The Updates cell shows only when updates
   wait. The check runs 2 minutes after the session starts and every 6
   hours, only when NetworkManager reports full connectivity
   (`simurvan system online`), with `simurvan update --dry-run --json`: it
   downloads and installs nothing, and a check that fails says nothing.
6. The menu has no footer of key hints.
7. Hibernate is offered only where it works. Installs use zram for swap, so
   logind answers no and the entry is hidden; real hibernation needs a
   swapfile on disk and a resume setting, a separate decision.

## Consequences

- The menu covers keeping the system right and ending the session, with
  nothing that does not work on this machine.
- Tests: `tests/shell_system_test.sh` (new, in CI), the `system_panel`
  unit tests, `tests/actions_test.sh`, `tests/lock_test.sh`,
  `tests/shell_bar_test.sh`, `tests/shell_logic_test.sh`,
  `tests/shell_appearance_test.sh`.
- Not checked: polkit prompts on a real session, real hardware, the bar's
  clock right after a time zone change.
