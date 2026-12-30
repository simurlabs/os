#!/usr/bin/env bash
# CI's own coverage and linting, with no network:
#
# - every test (tests/*_test.sh, tests/*_test.py) runs in a workflow: a
#   test that no job runs proves nothing (audit RC-8's keyring test was
#   merged unwired);
# - every shell script in the repository (*.sh, PKGBUILD, *.install, and
#   any file whose first line runs sh, bash, dash or ash) is on one of
#   tests/lint_test.sh's shellcheck lines, and each line follows what a
#   script sources (-x) from a search path it names (-P) (audit SH-23);
# - the test job puts the pinned ShellCheck and actionlint where
#   tests/lint_test.sh runs them (SH-23);
# - tests/ci/lint-tools.sh pins each tool to a version and a SHA-256 per
#   machine, and tests/ci/actionlint.sh refuses an actionlint whose
#   ShellCheck rule did not run (stand-in actionlint here; SH-23);
# - every job that runs steps sets timeout-minutes, so a hung step stops
#   long before GitHub's 6-hour default (audit RX-CI-12).
#
# Needs bash, git, python3 with PyYAML.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 25 <<<"$out")"
    fi
}
W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT

git -c safe.directory="$ROOT" -C "$ROOT" ls-files >"$W/files" ||
    { echo "not a git checkout: the list of scripts is git's"; exit 1; }

# Each part's files are what tests/run --list gives for it, with the job's
# and the step's if: evaluated for each matrix row; a condition it cannot
# read fails (Greptile on #467: a part turned off counted as running).
check "every test in tests/ runs in a workflow: once in each of its lanes, by a part that runs (tests/ci/coverage.py)" python3 "$ROOT/tests/ci/coverage.py" "$ROOT"
check "and a part turned off by its if: is seen as running nothing" python3 "$ROOT/tests/ci/coverage.py" "$ROOT" --self-test

# shellcheck disable=SC2016 # the child's own $1 and $f
check "a lane tests/run is given is one some file names, and every file names a known lane" bash -c '
cd "$1" && for f in tests/*_test.sh; do
    for l in $(bash tests/run --lanes-of "$f" | cut -d: -f2); do
        case " host root arch workflow " in *" $l "*) ;; *) echo "$f: lane $l"; exit 1 ;; esac
    done
done' _ "$ROOT"

# tests/run starts every file with no arguments: a file that needs a value
# (the binary) reads it from the environment (SIMURVAN_BIN), never only from
# $1 (Greptile on #467: nvim_test.sh lost its binary).
# shellcheck disable=SC2016 # the child's own $1
check "no test file needs an argument: tests/run gives none" bash -c '
cd "$1" && ! grep -nE "(^|[^-])\\\$\{1:\?" tests/*_test.sh' _ "$ROOT"

# A file that changes the machine itself (installs with pacman -U, edits
# /etc) would change it under every file beside it in the pool, and under
# those after it: it must run alone, last (Graphite on #467).
# shellcheck disable=SC2016 # the child's own $1 and $f
check "every test that installs into the system or edits /etc is exclusive" bash -c '
cd "$1" || exit 1
bad=0
for f in $(grep -lE "^\s*((check|ok|expect) \"[^\"]*\"\s+)?(sudo\s+)?pacman\s+-U\b|^\s*sed -i\S*( -E)? .* /etc/" tests/*_test.sh); do
    head -n 40 "$f" | grep -qx "# simurvan:exclusive" || { echo "$f changes the system but is not # simurvan:exclusive"; bad=1; }
done
exit "$bad"' _ "$ROOT"

# Files of one part run side by side in one machine: a file that writes
# git's global or system configuration changes it under the others
# (channel_lock_test.sh's safe.directory made package_test.sh's SH-M5
# check read two entries). A file sets it for its own git, in its env, or
# gives itself its own HOME; only a file that runs alone may write it.
# shellcheck disable=SC2016 # the child's own $1 and $f
check "no test file that runs beside others writes git's global or system configuration" bash -c '
cd "$1" || exit 1
bad=0
for f in $(grep -lE "git( -C \S+)? config (--global|--system)" tests/*_test.sh); do
    head -n 40 "$f" | grep -qx "# simurvan:exclusive" && continue
    grep -qE "^export HOME=" "$f" && ! grep -qE "git( -C \S+)? config --system" "$f" && continue
    echo "$f writes git configuration the files beside it read"; bad=1
done
exit "$bad"' _ "$ROOT"

# package_test.sh installs the package into the container: it runs alone,
# after every other file of its shard (Graphite on #467).
# shellcheck disable=SC2016 # the child's own $1 and $k
check "package_test.sh is exclusive, so it runs after the pool of its Arch shard" bash -c '
cd "$1" && bash tests/run --list --lane arch --group exclusive | grep -qx tests/package_test.sh' _ "$ROOT"

check "every job that runs steps sets timeout-minutes (RX-CI-12)" python3 - "$ROOT" <<'PY'
import glob, os, sys, yaml
os.chdir(sys.argv[1])
bare = []
for f in sorted(glob.glob(".github/workflows/*.yml")):
    for name, j in (yaml.safe_load(open(f)).get("jobs") or {}).items():
        t = j.get("timeout-minutes")
        if "steps" in j and not (isinstance(t, int) or (isinstance(t, str) and "${{" in t)):
            bare.append(f"{os.path.basename(f)}:{name}")
assert not bare, "no timeout-minutes: " + " ".join(bare)
PY

check "every shell script in the repository is on a shellcheck line of tests/lint_test.sh, which follows its sources (-x -P)" python3 - "$ROOT" "$W/files" <<'PY'
import glob, os, re, shlex, sys, yaml
root, listing = sys.argv[1], sys.argv[2]
os.chdir(root)
def is_shell(f):
    b = os.path.basename(f)
    if f.endswith(".sh") or b == "PKGBUILD" or f.endswith(".install"):
        return True
    try:
        first = open(f, "rb").readline(128).decode("utf-8", "replace")
    except OSError:
        return False
    return re.match(r"#!\s*\S*/(?:env\s+)?(?:ba|da|a)?sh\b", first) is not None
scripts = {f for f in open(listing).read().split("\n") if f and os.path.isfile(f) and is_shell(f)}
covered, bad = set(), []
for line in open("tests/lint_test.sh"):
    m = re.match(r'check "[^"]*" (shellcheck .*)$', line.rstrip("\n"))
    for cmd in [m.group(1)] if m else []:
        argv = shlex.split(cmd)
        if not argv or argv[0] != "shellcheck":
            continue
        opts = [a for a in argv[1:] if a.startswith("-")]
        if "-x" not in opts or "-P" not in argv:
            bad.append(f"no -x -P: {cmd.strip()[:100]}")
        args = argv[1:]
        files = [a for i, a in enumerate(args) if not a.startswith("-") and args[i - 1] != "-P"]
        for g in files:
            m = sorted(glob.glob(g))
            if not m:
                bad.append(f"matches nothing: {g}")
            covered.update(m)
missing = sorted(scripts - covered)
bad += [f"not shellchecked: {f}" for f in missing]
assert len(scripts) > 150, len(scripts)
assert not bad, "\n".join(bad)
PY

check "the test job puts the pinned linters on PATH for tests/lint_test.sh, which runs actionlint with them" python3 - "$ROOT" <<'PY'
import os, re, sys, yaml
root = sys.argv[1]
steps = yaml.safe_load(open(os.path.join(root, ".github/workflows/ci.yml")))["jobs"]["test"]["steps"]
runs = [s.get("run") or "" for s in steps]
pin = next(i for i, r in enumerate(runs) if "tests/ci/lint-tools.sh" in r)
assert 'echo "LINT_TOOLS=$RUNNER_TEMP/lint-tools" >>"$GITHUB_ENV"' in runs[pin], runs[pin]
first = next(i for i, r in enumerate(runs) if re.search(r"(^|\s)tests/run\b", r, re.M))
assert pin < first, (pin, first)
lint = open(os.path.join(root, "tests/lint_test.sh")).read()
assert 'check "the workflows (actionlint)" bash tests/ci/actionlint.sh "$tools"' in lint
assert 'tools=$LINT_TOOLS' in lint and "FAIL no shellcheck and actionlint in LINT_TOOLS" in lint
PY

# A hung file must be stopped by tests/run, its log printed and the files
# after it run, before the job's own limit cancels everything (Greptile on
# #467): every job that runs tests/run leaves 5 minutes beyond the limit.
check "every job that runs tests/run gives a file less time than the job by 5 minutes or more" python3 - "$ROOT/.github/workflows/ci.yml" <<'PY'
import re, sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
limit = int(str((w.get("env") or {}).get("SIMURVAN_TEST_FILE_TIMEOUT", "")) or 0)
assert limit > 0, "ci.yml sets no SIMURVAN_TEST_FILE_TIMEOUT"
for name, j in w["jobs"].items():
    if not any(re.search(r"(^|[;&|]\s*|sudo\s+)tests/run\b", s.get("run") or "", re.M) for s in j.get("steps") or []):
        continue
    t = j.get("timeout-minutes")
    assert isinstance(t, int) and t * 60 >= limit + 300, f"{name}: timeout-minutes {t} for a file limit of {limit} s"
PY

check "lint-tools.sh pins ShellCheck and actionlint to a version and a SHA-256 for x86_64 and aarch64" python3 - "$ROOT/tests/ci/lint-tools.sh" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
assert re.search(r"^SHELLCHECK_VERSION=\d+\.\d+\.\d+$", t, re.M)
assert re.search(r"^ACTIONLINT_VERSION=\d+\.\d+\.\d+$", t, re.M)
for arch in ("x86_64", "aarch64"):
    m = re.search(rf"^    {arch}\)\n        sc_arch=\S+ sc_sum=([0-9a-f]{{64}})\n        al_arch=\S+ al_sum=([0-9a-f]{{64}}) ;;$", t, re.M)
    assert m, arch
assert "pinned_fetch" in t and "tar -x" in t
PY

# tests/ci/actionlint.sh against stand-ins: actionlint that runs no
# ShellCheck (exit 0, says nothing) is refused before the workflows are
# read; one that reports the canary's SC2086 goes on to the workflows.
mkdir -p "$W/silent" "$W/works"
printf '#!/bin/sh\necho "$*" >>"%s/silent/calls"\nexit 0\n' "$W" >"$W/silent/actionlint"
cat >"$W/works/actionlint" <<S
#!/usr/bin/env bash
echo "\$*" >>"$W/works/calls"
case "\$*" in
    *canary.yml*) echo 'canary.yml:6:9: shellcheck reported issue in this script: SC2086:info:1:6: Double quote [shellcheck]'; exit 1 ;;
    *) exit 0 ;;
esac
S
printf '#!/bin/sh\necho "version: 0.11.0"\n' | tee "$W/silent/shellcheck" >"$W/works/shellcheck"
chmod +x "$W"/silent/* "$W"/works/*
check "actionlint.sh refuses an actionlint whose ShellCheck rule did not run" bash -c "! bash '$ROOT/tests/ci/actionlint.sh' '$W/silent' 2>'$W/silent/err' && grep -q 'ShellCheck rule did not run' '$W/silent/err' && [[ \$(wc -l <'$W/silent/calls') == 1 ]]"
check "actionlint.sh checks the workflows once the canary is reported, ignoring only concurrency's queue:" bash -c "bash '$ROOT/tests/ci/actionlint.sh' '$W/works' && [[ \$(wc -l <'$W/works/calls') == 2 ]] && tail -n1 '$W/works/calls' | grep -qxF -- '-no-color -shellcheck $W/works/shellcheck -ignore unexpected key \"queue\" for \"concurrency\" section'"

printf 'ci lint: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
