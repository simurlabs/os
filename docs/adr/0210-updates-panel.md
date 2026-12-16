# ADR 0210: The Updates panel

- Status: proposed (2026-12-16)
- Builds on: ADR 0019 (updates between two snapshots), ADR 0200 (how panels answer a person), ADR 0208 (quieter panels)

## Context

Saman (2026-12-16) asked for the panels in order, simple and clean;
Updates was next. Updating and rolling back were only on the command
line (`sudo simurvan update`, `sudo simurvan rollback`), and every
setting is meant to be a native panel that never opens a terminal.

## Decision

1. A new panel, Updates (SUPER+CTRL+G, and in the menu). It opens with
   its answer: "Up to date", "N updates", "Updating" or "Restart to
   finish", and under it when it last checked, or the line the update
   printed last while it runs.
2. Update now (U) runs `pkexec simurvan update -y`: the system's polkit
   agent asks for the password, and `simurvan update` takes its
   snapshots, checks the result and undoes a broken update as it always
   has. The panel writes nothing itself.
3. Check again (R) runs `simurvan update --dry-run --json`, new here, as
   the person (no root). The panel checks when opened if the last check
   is older than ten minutes.
4. The packages show plainly, name and old → new, the first eight.
5. Earlier systems: the list needs root, so it is shown only when asked
   (`pkexec simurvan rollback --list --json`, new here). Each system before
   an update, and the one as installed, is a row; rolling back takes
   Enter twice within 3 s and runs `pkexec simurvan rollback N`, which
   takes effect from the next boot.
6. After an update that needs a restart, or a roll back, the summary says
   so and a Restart row opens the Power panel.
7. A refused password (pkexec exit 126 or 127) is said in one plain line;
   any other failure says the command's last line.

## Consequences

- Updates and roll backs are reachable from the keyboard without a
  terminal; the CLI stays the one place that does the work.
- Previewed with a stand-in `simurvan` and `pkexec` (no password, sample
  packages and snapshots). A real update, the real polkit prompt and a
  real roll back are not verified.

## Tests

`tests/shell_updates_test.sh` (18 checks; none pass before) runs in CI.
`tests/shell_hci_test.sh` gains 4 ADR 0210 checks (56 in all).
Two Rust tests for `pending_json` and `snapshots_json`.
