#!/usr/bin/env bash
# simurvan:lane host
# ADR 0403: the themes bump pull request (bot/themes-bump, opened by
# simurvan-themes' Bump OS) is merged by itself once green, by
# packaging/themes-bump-merge.sh from .github/workflows/themes-bump-merge.yml.
# It merges only a pull request of this repository's own branch that
# moves nothing but `_commit`, `pkgver` and `pkgrel` of
# packaging/simurvan-themes/PKGBUILD, to a pin main may carry
# (packaging/themes-pin.sh), once every run and check of its head has
# finished green with a passed Tests run; a merge commit at the head it
# checked. A stand-in for GitHub's API (curl), no network. Needs bash,
# grep, sed, jq, base64.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
S=$ROOT/packaging/themes-bump-merge.sh
WF=$ROOT/.github/workflows/themes-bump-merge.yml
PASS=0 FAIL=0
ok() { if eval "$2"; then PASS=$((PASS + 1)); echo "ok   $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export work

# curl: records "METHOD PATH [BODY]" in $work/calls and answers from
# $work/f: os paths from $work/f/<name> files, the themes runs (for
# themes-pin.sh) always green. With -o it writes the body there and prints
# the status, as themes-bump-merge.sh asks; without, it prints the body.
mkdir -p "$work/bin" "$work/f"
cat >"$work/bin/curl" <<'C'
#!/usr/bin/env bash
out= method=GET data= url=
while (($#)); do
    case $1 in
        -o) out=$2; shift ;;
        -X) method=$2; shift ;;
        --data-binary) data=$2; shift ;;
        -w | -H | --retry | --retry-delay) shift ;;
        http*) url=$1 ;;
    esac
    shift
done
p=${url#https://api.test}
echo "$method $p $data" >>"$work/calls"
code=200 body='{}'
f=$work/f
case "$method $p" in
    "GET /repos/simurlabs/simurvan-themes/actions/workflows/"*)
        body='{"workflow_runs":[{"status":"completed","conclusion":"success","html_url":"https://runs/t"}]}'
        [[ ! -e $f/pin-red ]] || body='{"workflow_runs":[{"status":"completed","conclusion":"failure","html_url":"https://runs/t"}]}' ;;
    "GET /repos/simurlabs/os/pulls?state=open&head=simurlabs:bot/themes-bump&base=main&per_page=10") body=$(cat "$f/pulls") ;;
    "GET /repos/simurlabs/os/pulls/7/files?per_page=100") body=$(cat "$f/files") ;;
    "GET /repos/simurlabs/os/contents/packaging/simurvan-themes/PKGBUILD?ref=$HEAD")
        body=$(jq -n --arg c "$(base64 -w0 "$f/recipe")" '{content: $c}') ;;
    "GET /repos/simurlabs/os/actions/runs?head_sha=$HEAD&per_page=100") body=$(cat "$f/runs") ;;
    "GET /repos/simurlabs/os/commits/$HEAD/check-runs?per_page=100") body=$(cat "$f/checks") ;;
    "GET /repos/simurlabs/os/commits/$HEAD/status") body=$(cat "$f/status") ;;
    "GET /repos/simurlabs/os/pulls/7") body=$(cat "$f/pull") ;;
    "PUT /repos/simurlabs/os/pulls/7/merge") body='{"merged":true}' ;;
    "POST /repos/simurlabs/os/actions/workflows/"*"/dispatches") code=204 body= ;;
    *) code=404 ;;
esac
if [[ -n $out ]]; then
    printf '%s' "$body" >"$out"
    printf '%s' "$code"
else
    [[ $code == 2* ]] || exit 22
    printf '%s' "$body"
fi
C
chmod +x "$work/bin/curl"
HEAD=abcdefabcdefabcdefabcdefabcdefabcdefabcd
PIN=1111111111111111111111111111111111111111
export HEAD PATH="$work/bin:$PATH" THEMES_BUMP_API=https://api.test THEMES_PIN_API=https://api.test GH_TOKEN=t
sed -E "s/^_commit=.*/_commit=$PIN/; s/^pkgver=.*/pkgver=0.0.0.r9.g11111111/" "$ROOT/packaging/simurvan-themes/PKGBUILD" >"$work/recipe"
pin_patch='@@ -18,9 +18,9 @@\n \n pkgname=simurvan-themes\n-pkgver=0.0.0.r1.g9da9e6ff\n+pkgver=0.0.0.r9.g11111111\n pkgrel=1\n-_commit=9da9e6ff24ece75fdf2342efbc49807faaa238d7\n+_commit=1111111111111111111111111111111111111111'
green() { # a pin-only bump whose head passed everything
    jq -n --arg h "$HEAD" '[{number: 7, head: {sha: $h, ref: "bot/themes-bump", repo: {full_name: "simurlabs/os"}}}]' >"$work/f/pulls"
    printf '[{"filename":"packaging/simurvan-themes/PKGBUILD","patch":"%s"}]' "$pin_patch" >"$work/f/files"
    cp "$work/recipe" "$work/f/recipe"
    echo '{"workflow_runs":[{"name":"Tests","status":"completed","conclusion":"success"},{"name":"E2E","status":"completed","conclusion":"success"}]}' >"$work/f/runs"
    echo '{"check_runs":[{"name":"test (arch-1)","status":"completed","conclusion":"success"},{"name":"Build the ISO","status":"completed","conclusion":"skipped"},{"name":"Greptile Review","status":"completed","conclusion":"success"}]}' >"$work/f/checks"
    echo '{"state":"pending","total_count":0,"statuses":[]}' >"$work/f/status"
    echo '{"number":7,"mergeable":true}' >"$work/f/pull"
    rm -f "$work/f/pin-red"
}
go() { rm -f "$work/calls"; touch "$work/calls"; bash "$S" >"$work/out" 2>&1; }
merged() { grep -q '^PUT /repos/simurlabs/os/pulls/7/merge ' "$work/calls"; }

green; go; rc=$?
ok "green pin-only bump: merged, status 0" "((rc == 0)) && merged"
ok "... a merge commit at the head it checked" "grep '^PUT ' $work/calls | jq -R 'split(\" \")[2:] | join(\" \") | fromjson' | jq -e --arg h \"\$HEAD\" '.merge_method == \"merge\" and .sha == \$h' >/dev/null"
ok "... starts no workflow by hand" "! grep -q dispatches $work/calls"
green; THEMES_BUMP_DRY_RUN=1 go; rc=$?
ok "dry run: reads everything, writes nothing" "((rc == 0)) && ! merged && grep -q 'dry run: PUT' $work/out"

green; echo '[]' >"$work/f/pulls"; go; rc=$?
ok "no bump pull request: notice, status 0" "((rc == 0)) && ! merged && grep -q 'no open pull request' $work/out"
green; jq '.[0].head.repo.full_name = "someone/os"' "$work/f/pulls" >"$work/x" && mv "$work/x" "$work/f/pulls"; go; rc=$?
ok "a fork's bot/themes-bump: refused, status 1" "((rc == 1)) && ! merged"
green; printf '[{"filename":"packaging/simurvan-themes/PKGBUILD","patch":"%s"},{"filename":"packaging/build.sh","patch":"+x"}]' "$pin_patch" >"$work/f/files"; go; rc=$?
ok "a second file: refused, status 1" "((rc == 1)) && ! merged && grep -q 'not only packaging/simurvan-themes/PKGBUILD' $work/out"
green; printf '[{"filename":"packaging/simurvan-themes/PKGBUILD","patch":"%s\\n-source=(a)\\n+source=(b)"}]' "$pin_patch" >"$work/f/files"; go; rc=$?
ok "a recipe line besides the pin: refused, status 1" "((rc == 1)) && ! merged && grep -q 'more of' $work/out"
# Greptile on #496: a command after an allowed assignment is refused, and
# nothing of the branch's recipe is ever run.
green; evil="pkgver=0.0.0.r9.g11111111; touch $work/pwned"
printf '[{"filename":"packaging/simurvan-themes/PKGBUILD","patch":"@@ -1 +1 @@\\n-pkgver=0.0.0.r1.g9da9e6ff\\n+%s"}]' "$evil" >"$work/f/files"
sed -i "s|^pkgver=.*|$evil|" "$work/f/recipe"; go; rc=$?
ok "a command after pkgver=: refused, status 1, never run" "((rc == 1)) && ! merged && [[ ! -e $work/pwned ]] && grep -q 'literal' $work/out"
green; printf 'touch %s/pwned\n' "$work" >>"$work/f/recipe"; go; rc=$?
ok "the recipe at the head differs from main's beyond the pin (the patch says otherwise): refused, never run" "((rc == 1)) && ! merged && [[ ! -e $work/pwned ]] && grep -q \"is not main's with only the pin moved\" $work/out"
green; printf '[{"filename":"packaging/simurvan-themes/PKGBUILD","patch":"%s\\n+pkgver=0.0.0.r8.g11111111"}]' "$pin_patch" >"$work/f/files"; go; rc=$?
ok "a value set twice: refused" "((rc == 1)) && ! merged && grep -q 'more than once' $work/out"
green; touch "$work/f/pin-red"; go; rc=$?
ok "a pin main may not carry (its themes Check failed): refused, status 1" "((rc == 1)) && ! merged && grep -q 'may not carry' $work/out"

green; echo '{"workflow_runs":[{"name":"Tests","status":"in_progress","conclusion":null}]}' >"$work/f/runs"; go; rc=$?
ok "Tests still running: waits, status 0" "((rc == 0)) && ! merged && grep -q 'still being checked (Tests)' $work/out"
green; echo '{"check_runs":[{"name":"Greptile Review","status":"queued","conclusion":null}]}' >"$work/f/checks"; go; rc=$?
ok "a check run queued: waits" "((rc == 0)) && ! merged && grep -q 'still being checked' $work/out"
green; echo '{"workflow_runs":[{"name":"E2E","status":"completed","conclusion":"success"}]}' >"$work/f/runs"; go; rc=$?
ok "no Tests run yet: waits" "((rc == 0)) && ! merged && grep -q 'no passed Tests run' $work/out"
green; echo '{"check_runs":[{"name":"test (arch-2)","status":"completed","conclusion":"failure","html_url":"https://x"}]}' >"$work/f/checks"; go; rc=$?
ok "a failed check: not merged, status 1" "((rc == 1)) && ! merged && grep -q 'test (arch-2): failure' $work/out"
green; echo '{"workflow_runs":[{"name":"Tests","status":"completed","conclusion":"success"},{"name":"E2E","status":"completed","conclusion":"cancelled","html_url":"https://y"}]}' >"$work/f/runs"; go; rc=$?
ok "a cancelled run: not merged, status 1" "((rc == 1)) && ! merged"
green; echo '{"state":"failure","total_count":1}' >"$work/f/status"; go; rc=$?
ok "a failed commit status: not merged" "((rc == 1)) && ! merged"
green; echo '{"number":7,"mergeable":null}' >"$work/f/pull"; go; rc=$?
ok "GitHub not ready to merge: waits" "((rc == 0)) && ! merged && grep -q 'mergeable: null' $work/out"
green; env -u GH_TOKEN bash "$S" >"$work/out" 2>&1
# shellcheck disable=SC2034  # read by ok, through eval
rc=$?
ok "no token: refuses" "((rc == 1)) && grep -q 'GH_TOKEN is not set' $work/out"

# The workflow: only that branch, a merge by the App, every hour.
ok "workflow: started by that branch's runs and check suites only" "grep -qF \"github.event.workflow_run.head_branch == 'bot/themes-bump'\" $WF && grep -qF \"github.event.check_suite.head_branch == 'bot/themes-bump'\" $WF"
ok "workflow: every hour, in case an event was missed" "grep -qE '^    - cron: \"[0-9]+ \\* \\* \\* \\*\"' $WF"
ok "workflow: runs main's own script with the App's token only; its own token writes nothing" "grep -q 'ref: main' $WF && grep -q 'bash packaging/themes-bump-merge.sh' $WF && grep -qF 'GH_TOKEN: \${{ steps.app.outputs.token }}' $WF && ! grep -qE '^ +(contents|pull-requests|actions): write' $WF"
ok "workflow: says bump pull requests need no review bot's score" "grep -q 'exempt from the review bot' $WF"

echo "themes-bump-merge: $PASS passed, $FAIL failed"
((FAIL == 0))
