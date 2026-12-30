#!/usr/bin/env bash
# Open a pull request that changes one channel lock (ADR 0013, 0374): the
# Promote workflow's candidate and release jobs.
#
#   GH_TOKEN=... promote-pr.sh BRANCH LOCK TITLE BODY
#
# Commits LOCK (already written in the checkout) on a new branch, BRANCH
# with this run's id and attempt after it (a retried or repeated run never
# meets the branch an earlier one pushed, whose commit differs), pushes it
# with the checkout's token, and opens a ready pull request for main;
# merging it is the decision. The branch is written to GITHUB_OUTPUT as
# `branch` so the job can start its checks (packaging/dispatch-checks.sh).
# A repository that does not let Actions open pull requests (HTTP 403)
# leaves the branch pushed and says how to allow it; anything else fails.
# Environment: GH_TOKEN, GITHUB_REPOSITORY, GITHUB_OUTPUT (required);
# PROMOTE_API (default https://api.github.com), for tests.
set -Eeuo pipefail
shopt -s inherit_errexit

branch=${1:?BRANCH} lock=${2:?LOCK} title=${3:?TITLE} body=${4:?BODY}
die() { printf 'promote-pr: %s\n' "$*" >&2; exit 1; }
[[ $branch =~ ^promote/[A-Za-z0-9._-]+$ ]] || die "not a promote/ branch: $branch"
branch=$branch-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}
[[ $lock == packaging/channels/rc.lock || $lock == packaging/channels/stable.lock ]] || die "not a channel lock: $lock"
: "${GH_TOKEN:?}" "${GITHUB_REPOSITORY:?}" "${GITHUB_OUTPUT:?}"
api=${PROMOTE_API:-https://api.github.com}

git config --global --add safe.directory "$PWD"
git checkout -b "$branch"
git add -- "$lock"
git -c user.name="simurvan promote" -c user.email="noreply@github.com" commit -m "$title"
git push origin "$branch"
echo "branch=$branch" >>"$GITHUB_OUTPUT"

out=$(mktemp)
trap 'rm -f -- "$out"' EXIT
code=$(curl -sS -o "$out" -w '%{http_code}' -X POST -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
    "$api/repos/$GITHUB_REPOSITORY/pulls" \
    -d "$(jq -n --arg h "$branch" --arg t "$title" --arg b "$body" '{head: $h, base: "main", title: $t, body: $b, draft: false}')")
case $code in
201) echo "opened $(jq -r .html_url "$out")" ;;
403)
    # The work is done (branch pushed); only the pull request needs a
    # person: the repository does not let Actions open one.
    echo "::warning::branch $branch is ready; open its pull request by hand, or allow it once: Settings > Actions > General > Workflow permissions > Allow GitHub Actions to create and approve pull requests"
    ;;
*) die "could not open the pull request (HTTP $code): $(cat "$out")" ;;
esac
