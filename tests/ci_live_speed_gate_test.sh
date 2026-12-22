#!/usr/bin/env bash
# The live speed check's gate (ADR 0265), read from the workflow: on a pull
# request it warns and never blocks; on main (push) it fails the run, so a
# slower main still holds back packages; every other step is unchanged.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
ci = open(os.path.join(root, ".github/workflows/ci.yml")).read()
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
steps = re.split(r"\n      - ", ci)
speed = [st for st in steps if "MENU_PERF_LIVE=1" in st]
ok("one live speed step", len(speed) == 1)
st = speed[0] if speed else ""
ok("it may fail only on a pull request", "continue-on-error: ${{ github.event_name == 'pull_request' }}" in st)
ok("it has an id the warning reads", "id: speed" in st)
warn = [x for x in steps if "steps.speed.outcome == 'failure'" in x]
ok("a failure on a pull request is said as a warning",
   len(warn) == 1 and "github.event_name == 'pull_request'" in warn[0] and "::warning" in warn[0])
ok("no other step fails quietly on a condition", ci.count("continue-on-error: ${{") == 1)
others = [x for x in steps if "continue-on-error: true" in x]
ok("the only plain continue-on-error is the informational offscreen start", all("informational" in x for x in others))
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0265-the-live-speed-check-warns-on-pull-requests.md"))
   and "0265-the-live-speed-check-warns-on-pull-requests.md" in open(os.path.join(root, "docs/adr/README.md")).read())
print("ci live speed gate: %d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
