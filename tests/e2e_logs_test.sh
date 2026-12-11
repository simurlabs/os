#!/usr/bin/env bash
# Where ISO E2E keeps its logs and screens (audit SH-1): in the run's
# artifacts, each with an explicit retention, and never in a git branch of
# this repository (one orphan commit per job per run made 1,882 e2e/*
# branches and an 18 GB clone). Without the push no job needs to write
# the repository's contents. Reads .github/workflows/iso-e2e.yml as YAML.
# Needs bash, python3 with yaml; no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WF=${E2E_LOGS_WORKFLOW:-$ROOT/.github/workflows/iso-e2e.yml}

python3 - "$WF" <<'EOF'
import re
import sys

import yaml

wf = yaml.safe_load(open(sys.argv[1]))
passed = failed = 0


def check(name, cond):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print(f"FAIL {name}")


top = wf.get("permissions", {})
check("the workflow's own token reads contents only", top.get("contents") == "read")
for job, j in wf["jobs"].items():
    perms = j.get("permissions", {})
    check(f"{job}: does not write the repository's contents", perms.get("contents") != "write")
    for i, st in enumerate(j.get("steps", [])):
        run = st.get("run", "") or ""
        label = st.get("name") or st.get("uses") or (run.splitlines() or [""])[0]
        where = f"{job} step {i + 1} ({label})"
        check(f"{where}: pushes nothing with git", not re.search(r"\bgit\b[^\n]*\bpush\b", run))
        check(f"{where}: names no e2e/ branch", "refs/heads/e2e/" not in run)
        if str(st.get("uses", "")).startswith("actions/upload-artifact@"):
            days = (st.get("with") or {}).get("retention-days")
            check(f"{where}: says how long it is kept", isinstance(days, int) and 1 <= days <= 90)

# What only the branch carried is in the artifact now.
inst = next(s for s in wf["jobs"]["install"]["steps"]
            if (s.get("with") or {}).get("name") == "iso-e2e-logs")
paths = inst["with"]["path"].split()
for f in ("/tmp/iso-e2e/*.log", "/tmp/iso-e2e/*.tsv",
          "/tmp/iso-e2e/install-events.jsonl", "/tmp/iso-e2e/login-shell-ms"):
    check(f"iso-e2e-logs takes {f}", f in paths)
refuse = [s for s in wf["jobs"]["live"]["steps"]
          if str((s.get("with") or {}).get("name", "")).startswith(("refuse-e2e", "medium-e2e"))]
check("the refusal and medium tests' logs and screens are artifacts", len(refuse) == 3)

print(f"e2e_logs: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
EOF
