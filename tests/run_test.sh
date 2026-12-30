#!/usr/bin/env bash
# shellcheck disable=SC2016  # the inner bash -c lines read their own $1
# tests/run itself (ADR 0382), on a scratch tree of stand-in test files:
# a file that hangs is stopped at the per-file limit, reported with its log,
# and the others still finish; failing logs printed, passing ones not,
# GitHub annotations from every file replayed after the summary;
# shards that split every file once; skips listed but not failures; wrong
# arguments refused.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir -p "$W/t/tests"
cp "$ROOT/tests/run" "$W/t/tests/run"
printf '#!/usr/bin/env bash\necho fine\n' >"$W/t/tests/a_ok_test.sh"
printf '#!/usr/bin/env bash\necho SKIP no widget here\n' >"$W/t/tests/b_skip_test.sh"
printf '#!/usr/bin/env bash\necho "FAIL the thing broke"\necho "::error title=bad::the thing broke"\nexit 1\n' >"$W/t/tests/c_bad_test.sh"
# Hangs on purpose: what the per-file limit is for.
printf '#!/usr/bin/env bash\necho started\nexec sleep 600\n' >"$W/t/tests/d_hang_test.sh"
printf '#!/usr/bin/env bash\n# simurvan:lane arch\necho arch\n' >"$W/t/tests/e_arch_test.sh"
printf '#!/usr/bin/env bash\n# simurvan:exclusive\necho alone\n' >"$W/t/tests/f_alone_test.sh"
# Passes with a GitHub warning, as shell_live_speed_test.sh does when slow.
printf '#!/usr/bin/env bash\necho "::warning title=speed::the bar took 900 ms"\necho done\n' >"$W/t/tests/g_warn_test.sh"
run_all() { (cd "$W/t" && SIMURVAN_TEST_JOBS=4 timeout 45 bash tests/run); }

# The per-file limit (Greptile on #467: the job's own limit came first, so
# a hung file took the whole job down before its log was printed).
start=$SECONDS
out=$(SIMURVAN_TEST_FILE_TIMEOUT=3 run_all 2>&1); rc=$?
took=$((SECONDS - start))
check "a run with a failing file exits 1" test "$rc" = 1
check "a file that hangs is stopped at SIMURVAN_TEST_FILE_TIMEOUT, not at the job's limit" test "$took" -lt 60
check "... and is reported failed with its log and why" bash -c 'grep -q "FAIL  tests/d_hang_test.sh" <<<"$1" && grep -q "==> tests/d_hang_test.sh" <<<"$1" && grep -q "stopped after 3s" <<<"$1"' _ "$out"
check "the other files still ran: the failing one's log is printed" bash -c 'grep -q "==> tests/c_bad_test.sh" <<<"$1" && grep -q "FAIL the thing broke" <<<"$1"' _ "$out"
check "a passing file's log is not printed" bash -c '! grep -q "==> tests/a_ok_test.sh" <<<"$1" && grep -q "ok    tests/a_ok_test.sh" <<<"$1"' _ "$out"
# Every file's line carries its time, passing or failing, so
# tests/durations.tsv is refreshed from any run's log with every file in it,
# not only the ten slowest.
check "each file's line carries its time" bash -c '
grep -qE "^  ok    tests/a_ok_test\.sh  [0-9]+\.[0-9]s$" <<<"$1" &&
    grep -qE "^  FAIL  tests/c_bad_test\.sh \(exit [0-9]+\)  [0-9]+\.[0-9]s$" <<<"$1" &&
    [[ $(grep -cE "^  (ok|FAIL) .*  [0-9]+\.[0-9]s$" <<<"$1") == $(grep -cE "^  (ok|FAIL) " <<<"$1") ]]' _ "$out"
# Annotations from every file reach the runner's stdout after the summary
# (Greptile on #467: a passing file's ::warning was swallowed), once each:
# a failed file's log is printed with GitHub's commands stopped.
outonly=$(SIMURVAN_TEST_FILE_TIMEOUT=3 run_all 2>/dev/null)
check "a passing file's ::warning reaches the runner's stdout, after the summary" bash -c '
grep -qx "::warning title=speed::the bar took 900 ms" <<<"$1" &&
    [[ $(grep -n "^::warning title=speed" <<<"$1" | cut -d: -f1) -gt $(grep -n "^Slowest files" <<<"$1" | cut -d: -f1) ]] &&
    ! grep -q "==> tests/g_warn_test.sh" <<<"$1"' _ "$outonly"
check "a failed file's ::error is replayed once, its printed log has commands stopped" bash -c '
[[ $(grep -cx "::error title=bad::the thing broke" <<<"$1") == 2 ]] &&
    t=$(sed -n "s/^::stop-commands:://p" <<<"$1" | head -n1) && [[ -n $t ]] &&
    awk -v t="::$t::" "/^::stop-commands::/{on=1} \$0==t{on=0} !on && /^::error title=bad/{n++} END{exit n!=1}" <<<"$1"' _ "$outonly"
check "a skip is listed, not failed" bash -c 'grep -A3 "^Skipped checks" <<<"$1" | grep -q b_skip_test && grep -q "ok    tests/b_skip_test.sh" <<<"$1"' _ "$out"
check "the slowest files are listed" bash -c 'grep -A2 "^Slowest files" <<<"$1" | grep -q d_hang_test' _ "$out"
check "a host run leaves out the arch file" bash -c '! grep -q e_arch_test <<<"$1"' _ "$out"
check "the exclusive file runs after the pool" bash -c '[[ $(grep -E "^  (ok|FAIL) " <<<"$1" | tail -n1) == *f_alone_test.sh* ]]' _ "$out"

check "a run where every file passes exits 0" bash -c 'cd "$1" && SIMURVAN_TEST_JOBS=2 bash tests/run --only "tests/a_*" --only "f_*" >/dev/null' _ "$W/t"
check "--group fast leaves the exclusive file out, --group exclusive runs only it" bash -c '
cd "$1" && ! bash tests/run --list --group fast | grep -q f_alone && [[ $(bash tests/run --list --group exclusive) == tests/f_alone_test.sh ]]' _ "$W/t"
check "--lane arch runs only the arch file" bash -c 'cd "$1" && [[ $(bash tests/run --list --lane arch) == tests/e_arch_test.sh ]]' _ "$W/t"
check "three shards hold every host file exactly once" bash -c '
cd "$1" && diff <(for k in 1 2 3; do bash tests/run --list --shard "$k/3"; done | sort) <(bash tests/run --list | sort) >/dev/null &&
    [[ -z $(for k in 1 2 3; do bash tests/run --list --shard "$k/3"; done | sort | uniq -d) ]]' _ "$W/t"
# A shard is the same files whatever the worker count (Greptile on #467:
# --jobs 2 and --jobs 4 dealt the files differently), with recorded times
# that made it differ before: an exclusive file beside pooled ones.
printf 'tests/a_ok_test.sh\t30\ntests/b_skip_test.sh\t20\ntests/c_bad_test.sh\t20\ntests/f_alone_test.sh\t40\ntests/g_warn_test.sh\t10\n' >"$W/t/tests/durations.tsv"
check "--shard K/N lists the same files with --jobs 1, 2, 4 and 8" bash -c '
cd "$1" && for k in 1 2; do
    ref=$(bash tests/run --list --shard "$k/2" --jobs 1)
    for j in 2 4 8; do [[ $(bash tests/run --list --shard "$k/2" --jobs "$j") == "$ref" ]] || exit 1; done
done' _ "$W/t"
rm -f -- "$W/t/tests/durations.tsv"
for bad in "--shard 0/2" "--shard 3/2" "--shard x" "--group slow" "--lane moon" "--jobs 0" "--nope"; do
    # shellcheck disable=SC2086 # the words of a wrong argument
    check "refused with exit 2: $bad" bash -c 'cd "$1" && shift && bash tests/run "$@" >/dev/null 2>&1; [[ $? == 2 ]]' _ "$W/t" $bad
done

printf 'tests/run: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
