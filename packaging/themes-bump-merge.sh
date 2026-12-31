#!/usr/bin/env bash
# Merge the themes bump pull request once it is green (ADR 0403): the one
# open pull request from bot/themes-bump into main, which simurvan-themes'
# Bump OS workflow opens or updates. Run by
# .github/workflows/themes-bump-merge.yml after each check of that branch
# and every hour; by hand:
#
#   GH_TOKEN=... packaging/themes-bump-merge.sh
#
# It merges (a merge commit, at the head it checked) only when all hold:
# - the pull request comes from this repository's own bot/themes-bump into
#   main, and changes one file, packaging/simurvan-themes/PKGBUILD, and in
#   it only the lines `_commit=`, `pkgver=` and `pkgrel=`;
# - the recipe at its head is main's own with only those values moved,
#   each a literal (nothing of the branch is ever run);
# - that pin is one main may carry (packaging/themes-pin.sh: a themes
#   commit whose Check and Package passed on its main);
# - every workflow run and check run of its head has finished, each a
#   success or skipped, at least one of them a passed Tests run, and no
#   commit status says otherwise;
# - GitHub says it can be merged.
# A pin-only bump needs no review bot's score: what it brings was checked
# in simurvan-themes, and the pin itself by the runs above.
#
# Ends with a notice and status 0, changing nothing, when there is no such
# pull request or it is not green yet; with status 1 when the pull request
# is not a pin-only bump or a check failed, so a bad one is never merged
# and never goes unseen.
#
# Environment: GH_TOKEN, the simurvan-themes-bot App's token (contents and
# pull requests read and write, actions and checks read): a merge by the
# workflow's own token would start none of main's workflows, so Edge would
# never get the themes. THEMES_BUMP_DRY_RUN=1 reads everything and writes
# nothing. THEMES_BUMP_API (default https://api.github.com) and
# THEMES_BUMP_REPO (default simurlabs/os), for tests/themes_bump_merge_test.sh.
# Needs bash, curl, jq, base64.
set -Eeuo pipefail
shopt -s inherit_errexit
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
API=${THEMES_BUMP_API:-https://api.github.com}
REPO=${THEMES_BUMP_REPO:-simurlabs/os}
BRANCH=bot/themes-bump
RECIPE=packaging/simurvan-themes/PKGBUILD
W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
notice() { printf '::notice::themes-bump-merge: %s\n' "$*"; exit 0; }
die() { printf '::error::themes-bump-merge: %s\n' "$*" >&2; exit 1; }
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"

# call METHOD PATH [JSON]: the body on stdout; any status but 2xx fails.
call() {
    local code
    code=$(curl -sS -o "$W/body" -w '%{http_code}' -X "$1" \
        --retry 4 --retry-delay 3 --retry-all-errors \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        -H "Authorization: Bearer $GH_TOKEN" \
        ${3:+-H 'Content-Type: application/json' --data-binary "$3"} \
        "$API/repos/$REPO$2") || code=000
    [[ $code == 2* ]] || die "$1 $2: HTTP $code $(head -c 300 "$W/body" 2>/dev/null)"
    cat "$W/body"
}
write() {
    if [[ ${THEMES_BUMP_DRY_RUN:-} == 1 ]]; then
        echo "dry run: $1 $2" >&2
    else
        call "$@" >/dev/null
    fi
}

owner=${REPO%%/*}
pr=$(call GET "/pulls?state=open&head=$owner:$BRANCH&base=main&per_page=10" | jq -c '.[0] // empty')
[[ -n $pr ]] || notice "no open pull request from $BRANCH: nothing to merge"
n=$(jq -r .number <<<"$pr")
head=$(jq -r .head.sha <<<"$pr")
[[ $(jq -r .head.repo.full_name <<<"$pr") == "$REPO" ]] || die "#$n: $BRANCH is not this repository's own branch"

# Only the pin moves, to literal values: nothing of the branch's recipe is
# ever run. The recipe at its head must be main's own with those values.
files=$(call GET "/pulls/$n/files?per_page=100")
[[ $(jq -r '[.[] | .filename] | join(" ")' <<<"$files") == "$RECIPE" ]] ||
    die "#$n changes $(jq -r '[.[] | .filename] | join(", ")' <<<"$files"), not only $RECIPE: not merged"
changed=$(jq -r '.[0].patch // ""' <<<"$files" | grep -E '^[-+]' || true)
other=$(grep -Ev '^[-+](_commit=[0-9a-f]{40}|pkgver=[0-9a-z.]+|pkgrel=[1-9][0-9]*)$' <<<"$changed" || true)
[[ -z $other ]] || die "#$n changes more of $RECIPE than literal _commit, pkgver and pkgrel values: not merged"
cp -- "$HERE/simurvan-themes/PKGBUILD" "$W/PKGBUILD"
for k in _commit pkgver pkgrel; do
    v=$(sed -nE "s/^\+$k=(.*)$/\1/p" <<<"$changed")
    [[ $(wc -l <<<"$v") == 1 ]] || die "#$n sets $k more than once: not merged"
    [[ -z $v ]] || sed -i -E "s/^$k=.*/$k=$v/" "$W/PKGBUILD"
done
call GET "/contents/$RECIPE?ref=$head" | jq -r .content | base64 -d >"$W/head-PKGBUILD" ||
    die "#$n: cannot read $RECIPE at ${head:0:8}"
cmp -s "$W/PKGBUILD" "$W/head-PKGBUILD" ||
    die "#$n: $RECIPE at ${head:0:8} is not main's with only the pin moved: not merged"

# The pin is one main may carry; asked without the token.
env -u GH_TOKEN bash "$HERE/themes-pin.sh" check main 0.0.0 "$W/PKGBUILD" ||
    die "#$n pins a themes commit main may not carry: not merged"

# Every run of its head is green.
runs=$(call GET "/actions/runs?head_sha=$head&per_page=100")
checks=$(call GET "/commits/$head/check-runs?per_page=100")
status=$(call GET "/commits/$head/status")
bad=$(jq -r '.workflow_runs[] | select(.conclusion == "failure" or .conclusion == "cancelled" or .conclusion == "timed_out" or .conclusion == "action_required" or .conclusion == "startup_failure") | "\(.name): \(.conclusion) \(.html_url)"' <<<"$runs"
    jq -r '.check_runs[] | select(.status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not)) | "\(.name): \(.conclusion) \(.html_url)"' <<<"$checks")
[[ -z $bad ]] || die "#$n at ${head:0:8} has a failed check: not merged"$'\n'"$bad"
[[ $(jq -r .state <<<"$status") != failure && $(jq -r .state <<<"$status") != error ]] ||
    die "#$n at ${head:0:8}: a commit status failed: not merged"
waiting=$(jq -r '.workflow_runs[] | select(.status != "completed") | .name' <<<"$runs"
    jq -r '.check_runs[] | select(.status != "completed") | .name' <<<"$checks"
    [[ $(jq -r '.total_count' <<<"$status") == 0 || $(jq -r .state <<<"$status") == success ]] || echo "commit statuses")
[[ -z $waiting ]] || notice "#$n at ${head:0:8} is still being checked ($(tr '\n' ',' <<<"$waiting" | sed 's/,$//')): merged once green"
jq -e '[.workflow_runs[] | select(.name == "Tests" and .conclusion == "success")] | length > 0' <<<"$runs" >/dev/null ||
    notice "#$n at ${head:0:8} has no passed Tests run yet: merged once it has one"

mergeable=$(call GET "/pulls/$n" | jq -r '.mergeable')
[[ $mergeable == true ]] || notice "#$n: GitHub cannot merge it yet (mergeable: $mergeable)"

write PUT "/pulls/$n/merge" "$(jq -cn --arg s "$head" '{merge_method: "merge", sha: $s}')"
echo "merged #$n at ${head:0:8}"
