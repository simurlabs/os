#!/usr/bin/env bash
# ADR 0244: the heavy VM workflows (ISO E2E, E2E) run on every merge to
# main, by hand, and on a pull request only once it carries the full-ci
# label; the fast checks (CI) run on every pull request as before.
#   - each heavy workflow's triggers: workflow_dispatch, push to main with
#     the very paths its pull_request has (main keeps every check a pull
#     request could start), pull_request on opened, synchronize, reopened
#     and labeled;
#   - its gate, evaluated here for each event as GitHub would: push, by
#     hand, a pull request with and without the label, the label put on,
#     another label put on (no second run, nothing cancelled);
#   - every job of it waits on the gated job, or runs no VM; the speed
#     summary does not run for a held-back pull request;
#   - its concurrency cancels only a pull request's own earlier run, and an
#     unrelated label's run has a group of its own;
#   - CI runs on every pull request with no label needed, and no workflow
#     waits on the heavy ones (workflow_run).
# Needs python3 with PyYAML.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT/.github/workflows" <<'PY'
import glob, os, re, sys, yaml

WF = sys.argv[1]
PASS = FAIL = 0
def check(name, ok, detail=""):
    global PASS, FAIL
    if ok:
        PASS += 1
    else:
        FAIL += 1
        print(f"FAIL {name}" + (f": {detail}" if detail else ""))

def load(name):
    w = yaml.safe_load(open(os.path.join(WF, name)))
    on = w.get("on", w.get(True))
    return w, on

# ---- a small evaluator of the gate's expression language ---------------
TOK = re.compile(r"\s*(\|\||&&|!=|==|!|\(|\)|,|'[^']*'|[A-Za-z_][A-Za-z0-9_.*-]*)")
def tokens(s):
    s = s.strip()
    if s.startswith("${{") and s.endswith("}}"):
        s = s[3:-2]
    out, i = [], 0
    s = s.strip()
    while i < len(s):
        m = TOK.match(s, i)
        if not m:
            raise ValueError(f"cannot read {s[i:]!r}")
        out.append(m.group(1)); i = m.end()
        while i < len(s) and s[i].isspace():
            i += 1
    return out

def lookup(ctx, path):
    parts = path.split(".")
    cur = [ctx]
    for p in parts:
        nxt = []
        for c in cur:
            if p == "*":
                nxt.extend(c if isinstance(c, list) else [])
            elif isinstance(c, dict):
                nxt.append(c.get(p))
            else:
                nxt.append(None)
        cur = nxt
    return cur if "*" in parts else cur[0]

def evaluate(expr, ctx):
    if not expr.strip():
        return ctx["_success"]  # no if: success()
    t = tokens(expr); pos = [0]
    def peek(): return t[pos[0]] if pos[0] < len(t) else None
    def take(x=None):
        v = peek()
        if v is None or (x is not None and v != x):
            raise ValueError(f"wanted {x!r}, got {v!r} in {expr!r}")
        pos[0] += 1; return v
    def orx():
        v = andx()
        while peek() == "||":
            take(); r = andx(); v = v or r
        return v
    def andx():
        v = cmp()
        while peek() == "&&":
            take(); r = cmp(); v = v and r
        return v
    def cmp():
        v = unary()
        while peek() in ("==", "!="):
            op = take(); r = unary()
            v = (v == r) if op == "==" else (v != r)
        return v
    def unary():
        if peek() == "!":
            take(); return not unary()
        return atom()
    def atom():
        v = take()
        if v == "(":
            r = orx(); take(")"); return r
        if v.startswith("'"):
            return v[1:-1]
        if v == "contains":
            take("("); a = orx(); take(","); b = orx(); take(")")
            return b in (a or [])
        if v in ("always", "success", "cancelled"):
            take("("); take(")")
            return {"always": True, "success": ctx["_success"], "cancelled": False}[v]
        return lookup(ctx, v)
    r = orx()
    if pos[0] != len(t):
        raise ValueError(f"left over {t[pos[0]:]} in {expr!r}")
    return r

def event(name, action=None, labels=(), label=None):
    pr = {"labels": [{"name": n} for n in labels]} if name == "pull_request" else None
    return {"github": {"event_name": name, "event": {"action": action, "pull_request": pr,
                                                      "label": {"name": label} if label else None},
                       "ref": "refs/heads/main" if name == "push" else "refs/pull/7/merge",
                       "run_id": "99"}, "_success": True}

CASES = [
    ("a push to main", event("push"), True),
    ("a run by hand", event("workflow_dispatch"), True),
    ("a pull request opened without the label", event("pull_request", "opened"), False),
    ("a push to a pull request without the label", event("pull_request", "synchronize"), False),
    ("a push to a pull request with full-ci", event("pull_request", "synchronize", ["full-ci"]), True),
    ("a pull request reopened with full-ci", event("pull_request", "reopened", ["full-ci"]), True),
    ("full-ci put on", event("pull_request", "labeled", ["full-ci"], "full-ci"), True),
    ("another label put on a full-ci pull request", event("pull_request", "labeled", ["full-ci", "docs"], "docs"), False),
    ("another label put on a pull request without full-ci", event("pull_request", "labeled", ["docs"], "docs"), False),
]

HEAVY = {"iso-e2e.yml": "iso", "e2e.yml": "update-rollback"}
TYPES = ["opened", "synchronize", "reopened", "labeled"]
for name, gated in HEAVY.items():
    w, on = load(name)
    jobs = w["jobs"]
    check(f"{name}: runs by hand", "workflow_dispatch" in on)
    push, pr = on.get("push") or {}, on.get("pull_request") or {}
    check(f"{name}: runs on every push to main", push.get("branches") == ["main"], str(push.get("branches")))
    if name == "iso-e2e.yml":
        # ADR 0385: every push to main, since each publishes a new simurvan
        # and only the newest push's run can test what testing serves.
        check(f"{name}: every push to main starts it, whatever it changed", "paths" not in push and pr.get("paths"),
              f"push {push.get('paths')}")
    else:
        check(f"{name}: a push to main has every path a pull request has", push.get("paths") == pr.get("paths") and pr.get("paths"),
              f"push {push.get('paths')} vs pull_request {pr.get('paths')}")
    check(f"{name}: a pull request starts it on {TYPES}", pr.get("types") == TYPES, str(pr.get("types")))
    check(f"{name}: no other trigger", set(on) == {"workflow_dispatch", "push", "pull_request"}, str(list(on)))
    gate = jobs[gated].get("if", "")
    check(f"{name}: {gated} is gated on the full-ci label", "full-ci" in str(gate), str(gate))
    for what, ctx, want in CASES:
        try:
            got = bool(evaluate(str(gate), ctx))
        except ValueError as e:
            got = f"error: {e}"
        check(f"{name}: {what}: {'runs' if want else 'held back'}", got == want, f"got {got}")
    # every other job waits on the gated one (directly or through another),
    # so it skips with it; one that does not wait runs no VM.
    def needs(j):
        n = jobs[j].get("needs", [])
        return [n] if isinstance(n, str) else n
    def waits(j, seen=()):
        return any(n == gated or (n not in seen and waits(n, seen + (j,))) for n in needs(j))
    for j, job in jobs.items():
        if j == gated:
            continue
        text = yaml.safe_dump(job)
        if waits(j):
            cond = str(job.get("if", ""))
            if "always()" in cond:
                check(f"{name}: {j} runs after a skip (always()) only when {gated} ran",
                      f"needs.{gated}.result != 'skipped'" in cond, cond)
                ctx = event("pull_request", "synchronize")
                ctx["needs"] = {gated: {"result": "skipped"}}
                try:
                    check(f"{name}: {j} is held back with {gated}", evaluate(cond, ctx) is False)
                except ValueError as e:
                    check(f"{name}: {j}'s condition is read here", False, str(e))
        else:
            check(f"{name}: {j}, which does not wait on {gated}, runs no VM and is short",
                  not re.search(r"qemu|\.iso\b|e2e/.*\.sh", text) and "container" not in job and int(job.get("timeout-minutes", 999)) <= 5,
                  text[:300])
    c = w.get("concurrency") or {}
    grp, cip = str(c.get("group", "")), str(c.get("cancel-in-progress", ""))
    if name == "iso-e2e.yml":
        # ADR 0385: main's earlier run too, before the later push publishes
        # the simurvan its update would install over the commit under test.
        check(f"{name}: a pull request's earlier run, and main's push run, is cancelled", cip == "${{ github.event_name == 'pull_request' || (github.event_name == 'push' && github.ref == 'refs/heads/main') }}", cip)
        check(f"{name}: a run by hand has a group of its own, so no push cancels it and it cancels none",
              "github.event_name == 'workflow_dispatch' && format('-dispatch-{0}', github.run_id)" in grp, grp)
    else:
        check(f"{name}: only a pull request's own earlier run is cancelled", cip == "${{ github.event_name == 'pull_request' }}", cip)
    check(f"{name}: a pull request's runs share a group by its number", "github.event.pull_request.number || github.ref" in grp, grp)
    check(f"{name}: another label's run has a group of its own, so it cancels nothing",
          "github.event.label.name != 'full-ci'" in grp and "github.run_id" in grp, grp)

# CI: the fast checks on every pull request, no label needed.
w, on = load("ci.yml")
pr = on.get("pull_request", None)
check("ci.yml: every pull request, every path, the default events", pr is None or pr == {}, str(pr))
held = [j for j, job in w["jobs"].items() if "full-ci" in str(job.get("if", "")) or "label" in str(job.get("if", ""))]
check("ci.yml: no job of it waits for a label", not held, str(held))

# Nothing waits on the heavy workflows.
heavy_names = {load(n)[0]["name"] for n in HEAVY}
for f in sorted(glob.glob(os.path.join(WF, "*.yml"))):
    w, on = load(os.path.basename(f))
    wr = (on or {}).get("workflow_run") if isinstance(on, dict) else None
    if wr:
        check(f"{os.path.basename(f)}: does not wait on {sorted(heavy_names)}", not set(wr.get("workflows", [])) & heavy_names,
              str(wr.get("workflows")))

print(f"full_ci_label_test: {PASS} passed, {FAIL} failed")
sys.exit(1 if FAIL else 0)
PY
