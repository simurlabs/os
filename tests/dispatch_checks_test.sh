#!/usr/bin/env bash
# packaging/dispatch-checks.sh (audit SH-13): the snapshot and promote
# pull requests, opened with the job's GITHUB_TOKEN, get the checks a pull
# request of theirs would start, started by workflow_dispatch on their
# branch; chosen from the real workflows' pull_request triggers and paths,
# every refusal named. A stand-in for GitHub's API (curl), no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 15 <<<"$out")"
    fi
}
W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
export W ROOT

# curl: records "URL DATA AUTH" per call; answers FAKE_CODE_<workflow
# without .yml, - as _> (default 204).
mkdir -p "$W/bin"
cat >"$W/bin/curl" <<'S'
#!/usr/bin/env bash
url='' data='' out='' auth=''
while (($#)); do
    case $1 in
        -d) data=$2; shift ;;
        -o) out=$2; shift ;;
        -H) [[ $2 == Authorization:* ]] && auth=$2; shift ;;
        -w | -X | --retry) shift ;;
        http*) url=$1 ;;
    esac
    shift
done
echo "$url $data $auth" >>"$W/calls"
wf=${url%/dispatches}; wf=${wf##*/}; wf=${wf%.yml}; var=FAKE_CODE_${wf//-/_}
code=${!var:-204}
[[ $code == 204 ]] || echo '{"message":"Unexpected inputs provided"}' >"$out"
printf '%s' "$code"
S
chmod +x "$W/bin/curl"

# A checkout with one commit that changes FILES, as the job makes it.
repo() { # repo DIR FILE...
    local d=$1 f
    shift
    mkdir -p "$d/packaging"
    cp "$ROOT/packaging/dispatch-checks.sh" "$d/packaging/"
    git -C "$d" init -q
    git -C "$d" add -A
    git -C "$d" -c user.name=t -c user.email=t@invalid commit -q -m base
    for f in "$@"; do mkdir -p "$d/$(dirname -- "$f")"; echo changed >>"$d/$f"; done
    git -C "$d" add -A
    git -C "$d" -c user.name=t -c user.email=t@invalid commit -q -m change
}
run() { # run DIR BRANCH [env...]: the script in DIR against the real workflows
    local d=$1 b=$2
    shift 2
    : >"$W/calls"
    env PATH="$W/bin:$PATH" GH_TOKEN=tok GITHUB_REPOSITORY=simurlabs/os DISPATCH_API=https://api.invalid \
        DISPATCH_WORKFLOWS="$ROOT/.github/workflows" TMPDIR="$W" "$@" bash "$d/packaging/dispatch-checks.sh" "$b"
}
started() { sed -E 's|^https://api.invalid/repos/simurlabs/os/actions/workflows/([^/]+)/dispatches .*|\1|' "$W/calls" | sort | tr '\n' ' '; }

# The files Move snapshot commits: its git add line, read from the workflow.
mapfile -t snap < <(python3 - "$ROOT/.github/workflows/move-snapshot.yml" <<'PY'
import re, sys, yaml
for s in yaml.safe_load(open(sys.argv[1]))["jobs"]["move"]["steps"]:
    m = re.search(r"^\s*git add (.+)$", s.get("run") or "", re.M)
    if m:
        print("\n".join(m.group(1).split()))
PY
)
check "Move snapshot's git add names the files it changes" test "${#snap[@]}" -ge 5

repo "$W/snap" "${snap[@]}"
check "a snapshot move starts what its pull request would: CI, both E2Es, Limine, Broadcom wl and the aarch64 builds" \
    bash -c "$(declare -f run started); run '$W/snap' snapshot/2026-12-07 >'$W/out' && [[ \$(started) == 'aarch64-base.yml broadcom-wl.yml ci.yml e2e.yml iso-e2e.yml limine.yml packages-aarch64.yml ' ]]"
check "each on the branch, with the token, at GitHub's dispatch endpoint" \
    bash -c "grep -c '^https://api.invalid/repos/simurlabs/os/actions/workflows/[a-z0-9-]*\.yml/dispatches {\"ref\":\"snapshot/2026-12-07\"} Authorization: Bearer tok\$' '$W/calls' | grep -qx 7"
check "and says what it started" grep -qx 'started iso-e2e.yml on snapshot/2026-12-07' "$W/out"

repo "$W/promote" packaging/channels/stable.lock
check "a stable cut starts CI (its lock check) and both E2Es" \
    bash -c "$(declare -f run started); run '$W/promote' promote/2026-12-14 >/dev/null && [[ \$(started) == 'ci.yml e2e.yml iso-e2e.yml ' ]]"

repo "$W/rc" Cargo.toml
check "a new release branch starts CI (the tests rc waits on, ADR 0383)" \
    bash -c "$(declare -f run started); run '$W/rc' release/0.2 >/dev/null && [[ \$(started) == *'ci.yml '* ]]"

repo "$W/docs" docs/RELEASING.md
check "a change no path filter names still gets CI, which has none" \
    bash -c "$(declare -f run started); run '$W/docs' x >/dev/null && [[ \$(started) == 'ci.yml ' ]]"

check "a dispatch GitHub refuses fails the run, naming it, after trying the rest" \
    bash -c "$(declare -f run started); ! run '$W/promote' promote/2026-12-14 FAKE_CODE_e2e=422 >'$W/out' && [[ \$(started) == 'ci.yml e2e.yml iso-e2e.yml ' ]] && grep -q 'e2e.yml on promote/2026-12-14: HTTP 422' '$W/out' && grep -q 'not started: e2e.yml' '$W/out'"

# Stand-in workflows: what the script refuses rather than guesses.
mkdir -p "$W/wf-glob" "$W/wf-nodispatch"
printf 'on:\n  pull_request:\n    paths: ["packaging/?.sh"]\n  workflow_dispatch:\njobs: {}\n' >"$W/wf-glob/a.yml"
printf 'on:\n  pull_request:\njobs: {}\n' >"$W/wf-nodispatch/b.yml"
check "a path pattern it does not read (?) is refused, not guessed at" \
    bash -c "$(declare -f run); ! run '$W/promote' p DISPATCH_WORKFLOWS='$W/wf-glob' >'$W/out' 2>&1 && grep -q \"pattern 'packaging/?.sh'\" '$W/out' && [[ ! -s '$W/calls' ]]"
check "a check a pull request would start but no dispatch can is refused" \
    bash -c "$(declare -f run); ! run '$W/promote' p DISPATCH_WORKFLOWS='$W/wf-nodispatch' >'$W/out' 2>&1 && grep -q 'would start b.yml, which has no workflow_dispatch' '$W/out' && [[ ! -s '$W/calls' ]]"
check "no token, no run" bash -c "$(declare -f run); ! run '$W/promote' p GH_TOKEN= >'$W/out' 2>&1 && grep -q 'GH_TOKEN is not set' '$W/out'"

# The wiring: both jobs that push a branch start its checks once it is
# pushed, whatever became of the pull request, with actions: write.
check "Move snapshot and Promote's branch and release start their branch's checks after the push, with actions: write (audit SH-13)" python3 - "$ROOT/.github/workflows" "$ROOT/packaging/promote-pr.sh" <<'PY'
import sys, yaml
d = sys.argv[1]
promote_pr = open(sys.argv[2]).read()
for f, job in (("move-snapshot.yml", "move"), ("promote.yml", "branch"), ("promote.yml", "release")):
    w = yaml.safe_load(open(f"{d}/{f}"))
    j = w["jobs"][job]
    perms = j.get("permissions") or w.get("permissions")
    assert perms.get("actions") == "write", (f, job, perms)
    steps = j["steps"]
    runs = [s.get("run") or "" for s in steps]
    pushing = next(s for s in steps if s.get("id") == "push")
    if job == "branch":
        assert 'git push origin "release/$LINE"\n' + 'echo "branch=release/$LINE" >>"$GITHUB_OUTPUT"' in pushing["run"], (f, job)
    elif f == "promote.yml":
        # The push and the branch output live in packaging/promote-pr.sh.
        assert "bash packaging/promote-pr.sh " in pushing["run"], (f, job)
        assert 'git push origin "$branch"\n' + 'echo "branch=$branch" >>"$GITHUB_OUTPUT"' in promote_pr
    else:
        assert 'git push origin "$b"\n' + 'echo "branch=$b" >>"$GITHUB_OUTPUT"' in pushing["run"], f
    last = steps[-1]
    assert last["run"] == 'bash packaging/dispatch-checks.sh "$BRANCH"', (f, job, last)
    assert last["env"]["BRANCH"] == "${{ steps.push.outputs.branch }}", (f, job, last["env"])
    assert last["if"] == "${{ !cancelled() && steps.push.outputs.branch != '' }}", (f, job, last["if"])
    assert "python-yaml" in runs[0], (f, job, runs[0])
PY

# A run started by hand on a branch is not main's publish: Packages
# (aarch64) must not put it in the group its publish of main waits in,
# where it could replace that waiting publish.
check "a dispatched Packages (aarch64) run on a branch does not share main's publish group" python3 - "$ROOT/.github/workflows/packages-aarch64.yml" <<'PY'
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))["concurrency"]
assert c["group"] == "packages-aarch64-${{ github.ref == 'refs/heads/main' && 'publish' || github.ref }}", c
PY

printf 'dispatch checks: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
