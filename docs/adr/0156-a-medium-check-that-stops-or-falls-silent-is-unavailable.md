# 0156. A medium check that stops or falls silent is unavailable

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Audit fix RX-IN-2 (medium).
- Adds to how the installer waits for the medium's verdict
  ([0025](0025-trusted-medium-and-hardware-report.md),
  [0146](0146-the-medium-check-is-an-integrity-check-and-names-the-release-key.md)); neither body
  is edited.

## Context

`simurvan-medium-check.service` checks the boot medium in the background
and writes where it stands to `/run/simurvan/medium`: `checking` with its
progress about every 64 MiB, then a verdict. The installer begins only on
a good one. It took a missing file as "checking", and called the check
unavailable only when no word at all had come within 60 s
(`START_GRACE`). Once the service had written `checking`, nothing ended
the wait: a check killed before its verdict (out of memory, a signal), a
read that never returned (a failing stick in uninterruptible sleep) or a
word that could not be read stayed "checking" for good. The service has
no restart and no time limit. An unattended install (`--answers`) waited
for ever; the guided one could be left, but never installed without a
restart.

## Decision

1. **The service's last step writes the end.** `ExecStopPost=` runs
   `simurvan-installer --medium-stopped` however the check ended. When the
   state is not a verdict, it writes `unavailable`, naming systemd's
   `$SERVICE_RESULT` (`signal`, `oom-kill`, `exit-code`). A verdict
   already written stays.
2. **Silence ends the wait.** The installer watches the state
   (`medium::Watch`, on the monotonic clock): a check that has written
   nothing new for 5 minutes (`SILENCE`) while checking is
   `unavailable`. The check writes at least every 64 MiB, so only a
   stalled read reaches it; a slow medium that keeps writing is followed
   to its end, however long it takes. If the check speaks again, the
   installer follows it again.
3. **A word that cannot be read is `unavailable`**, not "checking": the
   service writes the state whole (a rename), so it never becomes a
   verdict.
4. `unavailable` refuses the install as before and says to restart from
   the stick; no time limit is put on the service itself, which would
   cut a slow but working check short.

## Consequences

- `--answers` ends with an error within 5 minutes of a stalled check,
  and at once after a killed one; the guided install shows why it cannot
  begin instead of waiting.
- A read that stalls for more than 5 minutes and then goes on is first
  refused, then followed again; the install still needs a good verdict.
- Tests: `medium::tests::a_check_that_falls_silent_is_unavailable`,
  `a_slow_check_that_keeps_talking_is_followed_to_its_end`,
  `a_word_that_cannot_be_read_is_unavailable`,
  `a_check_that_ended_before_its_verdict_leaves_unavailable`; the
  existing `a_check_that_never_starts_is_unavailable_after_the_grace`
  holds as before.
