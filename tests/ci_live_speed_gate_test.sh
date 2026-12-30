#!/usr/bin/env bash
# The live speed check's gate (ADR 0265), read from the file that runs it
# (tests/shell_live_speed_test.sh) and from the workflow: on a pull request
# a time over its limit warns and never blocks; anywhere else (main, a push)
# it fails the run, so a slower main still holds back packages. The QML
# errors it saw fail every run. No step of the workflow fails quietly.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, sys
root = sys.argv[1]
ci = open(os.path.join(root, ".github/workflows/ci.yml")).read()
st = open(os.path.join(root, "tests/shell_live_speed_test.sh")).read()
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
ok("the speed is timed alone, on Arch", "# simurvan:lane arch\n# simurvan:exclusive\n" in st)
ok("both live runs always run, a slow one recorded", st.count("|| slow=1") == 2)
ok("a slow run only warns on a pull request",
   '[[ ${GITHUB_EVENT_NAME:-} == pull_request ]]' in st and "::warning title=Menu, panel and bar speed::" in st)
ok("anywhere else a slow run fails",
   'echo "FAIL the menu\'s or the bar\'s speed is over its limit (ADR 0245, 0333)"; fails=1' in st)
ok("the QML errors fail every run", 'echo "FAIL QML errors while the menu and the panels opened"; fails=1' in st)
ok("the file's verdict is its exit status", st.rstrip().endswith('exit "$fails"'))
ok("no step of the workflow fails quietly", "continue-on-error" not in ci)
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0265-the-live-speed-check-warns-on-pull-requests.md"))
   and "0265-the-live-speed-check-warns-on-pull-requests.md" in open(os.path.join(root, "docs/adr/README.md")).read())
print("ci live speed gate: %d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
