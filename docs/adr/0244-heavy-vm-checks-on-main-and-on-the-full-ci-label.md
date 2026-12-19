# ADR 0244: The heavy VM checks run on main, by hand, and on a pull request with the full-ci label

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0037 (ISO E2E, its compression and its speed summary), ADR 0068 (the hardware harness's machines), ADR 0228 (the installed system's test of every panel)
- Changes: `.github/workflows/iso-e2e.yml` and `.github/workflows/e2e.yml` start on a pull request's `opened`, `synchronize`, `reopened` and `labeled` events and run their VM jobs on a pull request only when it carries the `full-ci` label; E2E now also runs on every push to `main` that touches what it proves; both cancel only a pull request's own earlier run; `tests/full_ci_label_test.sh` holds this

## Context

Saman (2026-12-19 16:31): CI is too slow and red too often. Every push to a
pull request that touched a crate, the shell, `system/`, `packaging/` or
`tests/e2e/` started two VM workflows besides CI:

- **ISO E2E** builds the ISO (its job allows 90 minutes) and then boots it
  in x86_64 UEFI VMs: the install and its two chains of boots, dual boot,
  the live ISO, the move to Limine and back, six GPUs, and one VM per
  machine of the hardware harness. Its jobs are the longest and the ones
  most exposed to the runners' timing (the known flakes of the install's
  first frame and of the GPU job's runner wait are both here).
- **E2E** boots an aarch64 VM without KVM for update, undo, rollback and a
  power cut (its job allows 300 minutes).

A pull request in progress is pushed many times; each push cancelled the
run before it and started both again. The fast checks (CI: Rust, MSRV,
Shell, actionlint, Quickshell, the Arch build, the signed repository) say
within minutes whether a change is sound; the VM workflows prove the
whole system and are wanted before a merge, not on every push of a draft.

## Decision

1. **On a pull request, the VM workflows wait for the `full-ci` label.**
   Both keep their `paths` and add `types: [opened, synchronize, reopened,
   labeled]`. ISO E2E's first job ("ISO inputs"), on which every job but
   the hardware machines' list waits, and E2E's one job carry:

   ```yaml
   if: github.event_name != 'pull_request' || (contains(github.event.pull_request.labels.*.name, 'full-ci') && (github.event.action != 'labeled' || github.event.label.name == 'full-ci'))
   ```

   A pull request without the label gets the run with its jobs skipped
   (skipped, not failed). Putting the label on starts the whole run; every
   later push to that pull request runs it again, as before. Another label
   put on starts nothing.
2. **Main keeps every check.** ISO E2E already ran on every push to `main`
   with its paths. E2E ran only by hand and on pull requests; it now runs
   on every push to `main` with the same paths as its pull request
   trigger, so a merge is never checked less than before. A run by hand
   (`workflow_dispatch`) is unchanged, and so are the snapshot and promote
   pull requests, whose checks `packaging/dispatch-checks.sh` starts by
   hand (audit SH-13): they still get both workflows whole.
3. **Concurrency.** Both cancel a pull request's run still going when the
   pull request starts another, and never a run on `main` (E2E's group was
   the ref alone, cancelling in progress always, which on `main` would have
   cancelled one merge's run with the next). A run started by another label
   gets a group of its own (the run id), so it cancels nothing.
4. **The speed summary** (ISO E2E, ADR 0037) runs only when "ISO inputs"
   ran: a held-back pull request has no run to sum up.
5. **The hardware machines' list** still runs on every such pull request:
   the hardware job's matrix is read from its output before that job's own
   `if`, so it cannot be skipped without breaking the matrix. It is a
   sparse checkout and one Python call (5 minutes allowed), no VM.
6. **Nothing waits on them.** No workflow starts from ISO E2E or E2E
   (`workflow_run`); a run by hand of ISO E2E that finds no kept ISO of a
   pull request builds the release one, as it already does.

`tests/full_ci_label_test.sh` (in CI's Shell job) reads both workflows and
evaluates the gate for a push to `main`, a run by hand, a pull request
with and without the label, the label put on, and another label put on;
it checks that every other job waits on the gated one or runs no VM, the
summary's condition, the concurrency, that `main` has every path a pull
request has, that CI still runs on every pull request with no label, and
that no workflow waits on the heavy ones. Against the workflows before
this change it fails 21 of its 43 checks.

## Consequences

- A pull request's pushes get CI only; its VM checks run once someone puts
  `full-ci` on it, which is to be done before it is merged (CONTRIBUTING).
- A pull request merged without the label is proven in VMs on `main`
  only, after the merge. Whether the label is required before a merge is
  for the repository's settings (a required check), not this file.
- The label `full-ci` has to exist in the repository; GitHub creates it
  when it is first put on from the pull request's page.
- Other workflows that build or boot on a pull request stay as they were:
  Limine's OVMF probes, the hardware kernels, the Broadcom driver build
  and the aarch64 package build run only when their own narrow paths
  change.

## Alternatives

- **Paths only, narrower.** Every crate goes into the ISO; narrowing the
  paths would let a change through that the ISO is built from.
- **Run the VM workflows nightly.** A pull request would then have no way
  to get them before a merge.
- **A draft pull request skips them.** A draft is pushed to the most, but
  Saman keeps pull requests in draft until he merges them, so the VM
  checks would never run on one.
