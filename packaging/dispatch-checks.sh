#!/usr/bin/env bash
# Start a branch's pull request checks by hand (audit SH-13).
#
#   GH_TOKEN=... packaging/dispatch-checks.sh BRANCH [BASE]
#
# Move snapshot and Promote push their branch and open its pull request
# with the job's GITHUB_TOKEN, and GitHub starts no pull_request or push
# workflow for what that token does: the snapshot/ and promote/ pull
# requests would wait with no checks until a person pushed to them. A
# workflow_dispatch made with the same token does start a run (GitHub's
# one exception), and its checks land on the branch's head commit, which
# is the pull request's.
#
# Started here: every workflow in .github/workflows/ that a pull request
# changing these files would start, the way GitHub decides it: its
# pull_request trigger, for main, and its paths (or paths-ignore) against
# the files that differ between BASE (default HEAD^, the one commit the
# job made) and HEAD. A pattern other than plain names, `*` (within one
# directory) and `**` (across them) is refused, not guessed at. A workflow
# such a pull request would start but that has no workflow_dispatch fails
# the run: it could never be started this way.
#
# Each dispatch is a POST to actions/workflows/FILE/dispatches with the
# branch as ref (needs actions: write); all are tried, and any that GitHub
# did not accept (HTTP 204) fails the run, naming it.
# Environment: GH_TOKEN and GITHUB_REPOSITORY (required); DISPATCH_API
# (default https://api.github.com) and DISPATCH_WORKFLOWS (default
# .github/workflows of this checkout), for tests/dispatch_checks_test.sh.
set -Eeuo pipefail
shopt -s inherit_errexit

die() { printf '::error::dispatch-checks: %s\n' "$*"; exit 1; }
(($# == 1 || $# == 2)) || { echo "usage: packaging/dispatch-checks.sh BRANCH [BASE]" >&2; exit 2; }
branch=$1 base=${2:-HEAD^}
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
[[ ${GITHUB_REPOSITORY:-} =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "GITHUB_REPOSITORY is not OWNER/REPO"
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WF=${DISPATCH_WORKFLOWS:-$ROOT/.github/workflows}
API=${DISPATCH_API:-https://api.github.com}

files=$(git -c safe.directory="$ROOT" -C "$ROOT" diff --name-only "$base" HEAD) ||
    die "cannot list what $branch changes against $base"
[[ -n $files ]] || die "$branch changes nothing against $base"

mapfile -t changed <<<"$files"
workflows=$(python3 - "$WF" "${changed[@]}" <<'PY'
import glob, os, re, sys, yaml

def pattern(p):
    if not re.fullmatch(r"[A-Za-z0-9._/*-]+", p) or "***" in p:
        sys.exit(f"pattern {p!r}: only names, * and ** are read here")
    return re.compile("".join(".*" if t == "**" else "[^/]*" if t == "*" else re.escape(t)
                              for t in re.split(r"(\*\*|\*)", p) if t) + r"\Z")

files = sys.argv[2:]
out, bad = [], []
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml"))):
    name = os.path.basename(f)
    w = yaml.safe_load(open(f))
    on = w.get("on", w.get(True))
    on = {on: None} if isinstance(on, str) else {k: None for k in on} if isinstance(on, list) else on or {}
    if "pull_request" not in on:
        continue
    pr = on["pull_request"] or {}
    if "branches" in pr and "main" not in pr["branches"]:
        continue
    if "paths" in pr:
        pats = [pattern(p) for p in pr["paths"]]
        hit = any(p.match(x) for x in files for p in pats)
    elif "paths-ignore" in pr:
        pats = [pattern(p) for p in pr["paths-ignore"]]
        hit = any(not any(p.match(x) for p in pats) for x in files)
    else:
        hit = True
    if not hit:
        continue
    if "workflow_dispatch" not in on:
        bad.append(name)
    out.append(name)
if bad:
    sys.exit("a pull request would start " + " ".join(bad) + ", which has no workflow_dispatch")
print("\n".join(out))
PY
) || die "cannot tell which checks $branch needs (above)"
[[ -n $workflows ]] || die "no workflow checks what $branch changes"

failed=()
while IFS= read -r wf; do
    code=$(curl -sS --retry 3 -o "${TMPDIR:-/tmp}/dispatch-$wf.json" -w '%{http_code}' -X POST \
        -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        "$API/repos/$GITHUB_REPOSITORY/actions/workflows/$wf/dispatches" \
        -d "$(jq -cn --arg r "$branch" '{ref: $r}')") || code=000
    if [[ $code == 204 ]]; then
        echo "started $wf on $branch"
    else
        echo "::error::dispatch-checks: $wf on $branch: HTTP $code $(head -c 300 "${TMPDIR:-/tmp}/dispatch-$wf.json" 2>/dev/null)"
        failed+=("$wf")
    fi
    rm -f -- "${TMPDIR:-/tmp}/dispatch-$wf.json"
done <<<"$workflows"
((${#failed[@]} == 0)) || die "not started: ${failed[*]}; start them on $branch by hand (Actions, Run workflow)"
