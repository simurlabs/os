#!/usr/bin/env python3
"""Which test files the workflows run (ADR 0382), read from the workflows.

Every step that runs tests/run is expanded for each row of its job's matrix
that runs it: the job's and the step's `if:` are evaluated for the row, the
arguments are read from the step's env (they never sit in the shell text,
audit SH-14), and `tests/run ... --list` says which files that part runs. A
condition this cannot read is an error, never a guess: a part that might not
run must not count as running anything. A tests/run step after another in
its job must still run when that one failed (!cancelled() or always()), so
a failed file never hides the files after it.

    tests/ci/coverage.py ROOT              fail unless every tests/*_test.sh
                                           runs, each once in its lane
    tests/ci/coverage.py ROOT --self-test  fail unless a part turned off by
                                           its `if:` is seen as not running
"""
import copy
import glob
import os
import re
import shlex
import subprocess
import sys

import yaml

MATRIX = re.compile(r"\$\{\{\s*matrix\.(\w+)\s*\}\}")
CALL = re.compile(r"(?:^|[;&|]\s*|sudo\s+(?:\w+=\S+\s+)*)(tests/run(?:\s.*)?)$")


class Unreadable(Exception):
    pass


def truth(expr, row, status="success"):
    """A GitHub expression of matrix comparisons, &&, ||, !, startsWith and
    the status functions, for one matrix row, with the steps before it in
    `status` (success, failure or cancelled). With no status function in
    it, a condition means success() && it, as GitHub reads it. Anything
    else is Unreadable."""
    if expr is None:
        return status == "success"
    e = str(expr).strip()
    if e.startswith("${{") and e.endswith("}}"):
        e = e[3:-2].strip()
    out, raw, i = [], [], 0
    tokens = re.compile(
        r"\s+|'(?:[^']|'')*'|matrix\.\w+|&&|\|\||==|!=|!|\(|\)|,|"
        r"startsWith|endsWith|contains|always\(\)|success\(\)|failure\(\)|cancelled\(\)|true|false|\d+")
    while i < len(e):
        m = tokens.match(e, i)
        if not m:
            raise Unreadable(f"cannot read the condition {expr!r} at {e[i:]!r}")
        t = m.group(0)
        i = m.end()
        if t.isspace():
            continue
        raw.append(t)
        if t.startswith("'"):
            out.append(repr(t[1:-1].replace("''", "'")))
        elif t.startswith("matrix."):
            out.append(f"_v({t[7:]!r})")
        else:
            out.append({"&&": " and ", "||": " or ", "!": " not ", "always()": "True",
                        "success()": str(status == "success"), "failure()": str(status == "failure"),
                        "cancelled()": str(status == "cancelled"), "true": "True", "false": "False",
                        "startsWith": "_sw", "endsWith": "_ew", "contains": "_ct"}.get(t, t))
    def _v(k):
        v = row.get(k)
        return "" if v is None else str(v)
    env = {"_v": _v, "_sw": lambda a, b: str(a).lower().startswith(str(b).lower()),
           "_ew": lambda a, b: str(a).lower().endswith(str(b).lower()),
           "_ct": lambda a, b: str(b).lower() in str(a).lower(), "__builtins__": {}}
    implicit = not any(t in ("always()", "success()", "failure()", "cancelled()") for t in raw)
    if implicit and status != "success":
        return False
    return bool(eval("".join(out), env))  # noqa: S307 - only the tokens above


def rows_of(job):
    m = (job.get("strategy") or {}).get("matrix") or {}
    if not m:
        return [{}]
    keys = [k for k in m if k not in ("include", "exclude")]
    rows = [{}]
    for k in keys:
        rows = [dict(r, **{k: v}) for r in rows for v in m[k]]
    if m.get("include"):
        rows = (rows if keys else []) + [dict(r) for r in m["include"]]
    return rows


def parts(root, workflows):
    """[(workflow, job, row, argv, files)] for every tests/run a row runs."""
    found = []
    for wf, w in workflows.items():
        for name, job in (w.get("jobs") or {}).items():
            if not any(CALL.search(l.strip()) for s in job.get("steps") or [] for l in (s.get("run") or "").split("\n")):
                continue
            for row in rows_of(job):
                if not truth(job.get("if"), row):
                    continue
                for step in job.get("steps") or []:
                    run = step.get("run") or ""
                    calls = [CALL.search(l.strip()) for l in run.split("\n")]
                    calls = [c.group(1) for c in calls if c]
                    if not calls or not truth(step.get("if"), row):
                        continue
                    env = {k: MATRIX.sub(lambda m: str(row.get(m.group(1), "")), str(v))
                           for k, v in (step.get("env") or {}).items()}
                    for call in calls:
                        # "${a[@]}" is the words read from $TESTS_RUN_ARGS.
                        call = call.replace('"${a[@]}"', "$TESTS_RUN_ARGS")
                        if MATRIX.search(call):
                            raise Unreadable(f"{wf}:{name}: an expression pasted into the shell (SH-14): {call}")
                        def var(m):
                            if m.group(1) not in env:
                                raise Unreadable(f"{wf}:{name}: ${m.group(1)} is not in the step's env: {call}")
                            return env[m.group(1)]
                        argv = shlex.split(re.sub(r"\$\{?(\w+)\}?", var, call))
                        out = subprocess.run(["bash", *argv, "--list"], cwd=root, capture_output=True,
                                             text=True, check=True).stdout.split()
                        found.append((wf, name, row, argv, out))
    return found


def hidden_after_failure(workflows):
    """Steps that run tests/run after another tests/run step of their job,
    for a row, but would be skipped when that earlier one fails: a failed
    file must never hide the results of the files after it (Greptile on
    #467: the root files after the host-exclusive ones)."""
    bad = []
    for wf, w in workflows.items():
        for name, job in (w.get("jobs") or {}).items():
            steps = [st for st in job.get("steps") or []
                     if any(CALL.search(l.strip()) for l in (st.get("run") or "").split("\n"))]
            if len(steps) < 2:
                continue
            for row in rows_of(job):
                if not truth(job.get("if"), row):
                    continue
                seen = False
                for step in job.get("steps") or []:
                    if not any(CALL.search(l.strip()) for l in (step.get("run") or "").split("\n")):
                        continue
                    if not truth(step.get("if"), row):
                        continue
                    if seen and not truth(step.get("if"), row, status="failure"):
                        bad.append(f"{wf}:{name} {row.get('shard', row)}: a tests/run step after another is "
                                   f"skipped when that one fails (if: {step.get('if')!r}; use !cancelled() &&)")
                    seen = True
    return bad


def lanes_of(root, f):
    out = subprocess.run(["bash", "tests/run", "--lanes-of", f], cwd=root, capture_output=True, text=True,
                         check=True).stdout
    return out.split(":", 1)[1].split()


def problems(root, workflows):
    ps = parts(root, workflows)
    named = "\n".join(s.get("run") or "" for w in workflows.values() for j in (w.get("jobs") or {}).values()
                      for s in j.get("steps") or [])
    tests = sorted(glob.glob(os.path.join(root, "tests", "*_test.sh")))
    tests = [os.path.relpath(t, root) for t in tests]
    bad = []
    for t in tests:
        where = [(wf, job, " ".join(argv)) for wf, job, row, argv, files in ps if t in files]
        for lane in lanes_of(root, t):
            if lane == "workflow":
                if f"tests/{os.path.basename(t)}" not in named:
                    bad.append(f"{t}: lane workflow, but no workflow step names it")
                continue
            mine = [w for w in where if re.search(rf"--lane[ =]{lane}\b", w[2]) or
                    (lane == "host" and "--lane" not in w[2])]
            if not mine:
                bad.append(f"{t}: lane {lane}, but no part of a workflow runs it")
            elif len(mine) > 1:
                bad.append(f"{t}: lane {lane}, run by {len(mine)} parts: {mine}")
    return bad + hidden_after_failure(workflows), ps


def load(root):
    return {os.path.basename(f): yaml.safe_load(open(f)) for f in glob.glob(os.path.join(root, ".github/workflows/*.yml"))}


def main():
    root = sys.argv[1]
    workflows = load(root)
    if sys.argv[2:] == ["--self-test"]:
        # The status functions, as GitHub reads them after a failed step.
        r = {"shard": "exclusive"}
        for cond, status, want in [
                ("matrix.shard == 'exclusive'", "success", True),
                ("matrix.shard == 'exclusive'", "failure", False),
                ("${{ !cancelled() && matrix.shard == 'exclusive' }}", "failure", True),
                ("${{ !cancelled() && matrix.shard == 'exclusive' }}", "cancelled", False),
                ("${{ !cancelled() && matrix.shard == 'fast-1' }}", "failure", False),
                ("always() && matrix.shard == 'exclusive'", "cancelled", True),
                ("failure() && matrix.shard == 'exclusive'", "success", False)]:
            assert truth(cond, r, status) is want, f"{cond!r} after {status}: want {want}"
        # A second tests/run step that a failure skips is reported.
        w = copy.deepcopy(workflows)
        for job in w["ci.yml"]["jobs"].values():
            for s in job.get("steps") or []:
                if "--lane root" in (s.get("run") or ""):
                    s["if"] = str(s.get("if") or "").replace("!cancelled() &&", "")
        assert hidden_after_failure(w), "a root step skipped after a failure was not reported"
        print("ok: !cancelled(), always() and failure() read as GitHub does; a step a failure skips is reported")
        # Turn the first part with several rows off for all rows but one:
        # its other rows' files must then be found missing.
        w = copy.deepcopy(workflows)
        for job in w["ci.yml"]["jobs"].values():
            step = next((s for s in job.get("steps") or []
                         if any(CALL.search(l.strip()) for l in (s.get("run") or "").split("\n"))), None)
            if step is None:
                continue
            on = [r for r in rows_of(job) if truth(job.get("if"), r) and truth(step.get("if"), r)]
            keyed = [k for k in on[0] if len({str(r.get(k)) for r in on}) == len(on)] if len(on) > 1 else []
            if keyed:
                k, cond = keyed[0], step.get("if")
                step["if"] = (f"({cond}) && " if cond else "") + f"matrix.{k} == '{on[0][k]}'"
                bad, _ = problems(root, w)
                assert bad, "a part turned off by its if: still counted as running its files"
                print(f"ok: with only {k}={on[0][k]!r} on, {len(bad)} files are seen missing")
                return
        sys.exit("no part with several rows to turn off")
    bad, ps = problems(root, workflows)
    assert len(ps) >= 3, f"only {len(ps)} parts run tests/run"
    if bad:
        sys.exit("\n".join(bad))
    print(f"ok: every tests/*_test.sh runs, once in each of its lanes, in {len(ps)} parts")


if __name__ == "__main__":
    try:
        main()
    except Unreadable as e:
        sys.exit(f"coverage: {e}")
