#!/usr/bin/env bash
# Which simurvan-themes a branch may pin (ADR 0401). Reads `_commit` and
# pkgver of packaging/simurvan-themes/PKGBUILD (pkgver is the version of
# the pinned commit; that recipe's prepare() refuses any other) and says
# whether BRANCH, whose Cargo version is VERSION, may serve it:
#
#   main          only a commit of simurvan-themes' main whose latest Check
#                 run and latest Package run for its push both concluded
#                 success (Edge: every green themes commit, moved there by
#                 that repository's bump pull request). Asked of GitHub's
#                 API; an answer that cannot be read refuses.
#   release/X.Y   X.Y.Z or X.Y.ZrcN only: a release tag of the line X.Y,
#                 never a commit between tags. Release candidate gets
#                 new themes only when they were tagged for it.
#                 With VERSION final (X.Y.Z, no -rc.N), X.Y.Z only:
#                 Stable is Release candidate's bytes, so the last
#                 candidate serves the themes' release, not a candidate.
#   anything else no rule (it feeds no channel, ADR 0383)
#
#   packaging/themes-pin.sh check BRANCH VERSION [PKGBUILD]
#
# Environment: GH_TOKEN (optional; any token, the runs are public, it only
# lifts the rate limit), THEMES_PIN_API (default https://api.github.com)
# and THEMES_PIN_REPO (default simurlabs/simurvan-themes), for
# tests/themes_pin_test.sh. Needs bash, curl and jq on main.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
die() { printf 'themes-pin: %s\n' "$*" >&2; exit 1; }
[[ ${1:-} == check ]] || die "usage: themes-pin.sh check BRANCH VERSION [PKGBUILD]"
branch=${2:?BRANCH} version=${3:?VERSION} recipe=${4:-$HERE/simurvan-themes/PKGBUILD}
API=${THEMES_PIN_API:-https://api.github.com}
REPO=${THEMES_PIN_REPO:-simurlabs/simurvan-themes}
# shellcheck disable=SC2016  # expanded by the inner bash
pv=$(bash -c 'source "$1"; printf %s "$pkgver"' _ "$recipe") || die "cannot read $recipe"
[[ -n $pv ]] || die "$recipe has no pkgver"

# green COMMIT WORKFLOW-FILE: its latest run for a push to main passed.
green() {
    local c=$1 wf=$2 body run
    body=$(curl -fsSL --retry 5 --retry-delay 2 --retry-all-errors \
        -H 'Accept: application/vnd.github+json' \
        ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} \
        "$API/repos/$REPO/actions/workflows/$wf/runs?head_sha=$c&branch=main&event=push&per_page=100") ||
        die "cannot read the $wf runs of $REPO $c: refused, as an unchecked pin"
    run=$(jq -r '.workflow_runs | if type == "array" then (.[0] // {} | "\(.status // "none") \(.conclusion // "-") \(.html_url // "-")") else "unreadable - -" end' <<<"$body") ||
        die "cannot read the $wf runs of $REPO $c: refused, as an unchecked pin"
    read -r status conclusion url <<<"$run"
    if [[ $status == none ]]; then
        die "main must pin a simurvan-themes commit whose $wf passed on its main; $c has no run of a push to main"
    fi
    [[ $status == completed && $conclusion == success ]] ||
        die "main must pin a simurvan-themes commit whose $wf passed on its main; $c: $status, $conclusion ($url)"
    printf 'themes-pin: %s %s passed: %s\n' "${c:0:8}" "$wf" "$url"
}

if [[ $branch == main ]]; then
    # shellcheck disable=SC2016  # expanded by the inner bash
    commit=$(bash -c 'source "$1"; printf %s "${_commit:-}"' _ "$recipe") || die "cannot read $recipe"
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || die "$recipe pins no full _commit"
    green "$commit" check.yml
    green "$commit" package.yml
elif [[ $branch =~ ^release/([0-9]+)\.([0-9]+)$ ]]; then
    line=${BASH_REMATCH[1]}.${BASH_REMATCH[2]}
    lre=${line//./\\.}
    if [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        [[ $pv =~ ^${lre}\.[0-9]+$ ]] ||
            die "$branch is at its release ($version): it must pin the themes' release v$line.Z, not $pv"
    else
        [[ $pv =~ ^${lre}\.[0-9]+(rc[1-9][0-9]*)?$ ]] ||
            die "$branch must pin a themes tag v$line.Z-rc.N or v$line.Z, not $pv (a commit between tags reaches Edge only)"
    fi
fi
printf 'themes-pin: %s may serve simurvan-themes %s\n' "$branch" "$pv"
