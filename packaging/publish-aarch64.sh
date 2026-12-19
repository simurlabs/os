#!/usr/bin/env bash
# Publish the aarch64 copy (ADR 0016, 0017): one GitHub release of
# $REPO_GITHUB per repository and date, aarch64-<repo>-YYYY.MM.DD, holding
# the packages, their signatures and the signed database.
#
#   GH_TOKEN=... packaging/publish-aarch64.sh WORK
#
# WORK is the work directory of `packaging/aarch64-snapshot.sh all` (the
# lock's files, signed with the repository key). Per repository:
#
# - a published release is never changed: when its assets are exactly the
#   expected names, and every package asset has the local file's SHA-256,
#   it is left alone; otherwise publishing stops;
# - a draft (a run that failed half-way) is deleted and made again;
# - a new release is made as a draft, packages and signatures are uploaded
#   first and the databases last, every asset's name, size and SHA-256 is
#   checked against the local file, and only then the release is made
#   public, never as the repository's "latest".
#
# GH_TOKEN needs Contents: write on $REPO_GITHUB and nothing else. For
# tests: PUBLISH_API and PUBLISH_UPLOADS replace GitHub's API addresses.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=aarch64.conf
source "${AARCH64_CONF:-$HERE/aarch64.conf}"
die() { printf 'publish-aarch64: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

W=${1:?WORK}
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
for t in curl jq sha256sum; do command -v "$t" >/dev/null || die "$t is missing"; done
W=$(cd -- "$W" && pwd)
[[ -f $W/locked && -s $W/list.tsv ]] || die "$W is not a copy made from the lock (aarch64-snapshot.sh all)"
API=${PUBLISH_API:-https://api.github.com}/repos/$REPO_GITHUB
UPLOADS=${PUBLISH_UPLOADS:-https://uploads.github.com}/repos/$REPO_GITHUB

gh_api() { # gh_api METHOD URL [curl args...]
    local m=$1 u=$2
    shift 2
    curl -fsS --retry 3 -X "$m" -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@" "$u"
}
# Every release, or every asset of one release, all pages.
pages() { # pages URL
    local page=1 batch out='[]'
    while :; do
        batch=$(gh_api GET "$1?per_page=100&page=$page")
        [[ $(jq length <<<"$batch") -gt 0 ]] || break
        out=$(jq -s 'add' <(printf '%s' "$out") <(printf '%s' "$batch"))
        page=$((page + 1))
    done
    printf '%s' "$out"
}
sha() { sha256sum <"$1" | cut -d' ' -f1; }

# The files of one repository as they are published: name<TAB>path.
expected() { # expected REPO
    local r=$1 f
    for f in "$W/repo/$r"/*.pkg.tar.*; do
        [[ $f == *.sig ]] && continue
        printf '%s\t%s\n%s.sig\t%s.sig\n' "${f##*/}" "$f" "${f##*/}" "$f"
    done
    for f in db files; do
        printf 'simurvan-%s.%s\t%s\n' "$r" "$f" "$W/repo/$r/simurvan-$r.$f.tar.gz"
        printf 'simurvan-%s.%s.sig\t%s\n' "$r" "$f" "$W/repo/$r/simurvan-$r.$f.tar.gz.sig"
    done
}

# Assets against the expected files: exactly the same names, each one
# fully uploaded, and the same SHA-256 for every file in $2 (a pattern:
# packages only for a published release, whose databases were signed on
# another day; everything for one we just uploaded).
compare() { # compare ASSETS_JSON WHICH(packages|all) EXPECTED_FILE
    local assets=$1 which=$2 exp=$3 name path dig
    # comm, not diff or cmp: coreutils is in every image this runs in.
    local d
    d=$(LC_ALL=C comm -3 <(jq -r '.[].name' <<<"$assets" | LC_ALL=C sort) <(cut -f1 "$exp" | LC_ALL=C sort))
    if [[ -n $d ]]; then
        sed 's/^\t/  missing: /; t; s/^/  unexpected: /' <<<"$d" >&2
        echo "the release's asset names are not the expected ones" >&2
        return 1
    fi
    while IFS=$'\t' read -r name path; do
        [[ $which == all || ($name == *.pkg.tar.* && $name != *.sig) ]] || continue
        dig=$(jq -r --arg n "$name" '.[] | select(.name == $n) | "\(.state) \(.size) \(.digest)"' <<<"$assets")
        [[ $dig == "uploaded $(stat -c %s -- "$path") sha256:$(sha "$path")" ]] ||
            { echo "$name: on GitHub $dig, here $(stat -c %s -- "$path") sha256:$(sha "$path")" >&2; return 1; }
    done <"$exp"
}

upload() { # upload RELEASE_ID NAME PATH: retried; a partial asset is removed first
    local rid=$1 name=$2 path=$3 try got id
    for try in 1 2 3; do
        id=$(pages "$API/releases/$rid/assets" | jq -r --arg n "$name" '.[] | select(.name == $n) | .id')
        [[ -z $id ]] || gh_api DELETE "$API/releases/assets/$id" >/dev/null
        if got=$(gh_api POST "$UPLOADS/releases/$rid/assets?name=$name" \
            -H "Content-Type: application/octet-stream" --data-binary "@$path"); then
            # GitHub renames names outside [A-Za-z0-9._-]; pacman would not
            # find such a file. aarch64-snapshot.sh never makes one.
            [[ $(jq -r .name <<<"$got") == "$name" ]] || die "GitHub stored $name as $(jq -r .name <<<"$got")"
            return 0
        fi
        say "upload of $name failed (try $try)"
        sleep $((try * 5))
    done
    die "cannot upload $name"
}

publish_repo() { # publish_repo REPO
    local r=$1 tag exp releases rel rid assets n name path
    tag=$(bash "$HERE/aarch64-snapshot.sh" tag "$r")
    exp=$(mktemp)
    expected "$r" >"$exp"
    n=$(wc -l <"$exp")
    ((n <= AARCH64_ASSET_LIMIT)) || die "$tag: $n assets, over $AARCH64_ASSET_LIMIT"
    releases=$(pages "$API/releases")
    rel=$(jq -c --arg t "$tag" '[.[] | select(.tag_name == $t and (.draft | not))] | first // empty' <<<"$releases")
    if [[ -n $rel ]]; then
        rid=$(jq -r .id <<<"$rel")
        assets=$(pages "$API/releases/$rid/assets")
        compare "$assets" packages "$exp" ||
            die "$tag is published and differs from the lock: a published date is never changed (ADR 0017)"
        say "$tag: published, $n assets, same as the lock"
        rm -f -- "$exp"
        return 0
    fi
    while read -r rid; do
        gh_api DELETE "$API/releases/$rid" >/dev/null
        say "$tag: removed a draft left by an earlier run"
    done < <(jq -r --arg t "$tag" '.[] | select(.draft and (.tag_name == $t or .name == $t)) | .id' <<<"$releases")

    rel=$(gh_api POST "$API/releases" -d "$(jq -n --arg t "$tag" '{
        tag_name: $t, name: $t, draft: true, prerelease: false, make_latest: "false",
        body: "aarch64 packages (preview), copied from Arch Linux Ports, checked and signed by Simurvan (ADR 0016, 0017). Immutable: never edited after publication."}')")
    rid=$(jq -r .id <<<"$rel")
    [[ $rid =~ ^[0-9]+$ ]] || die "$tag: no release id"
    # Packages and signatures first, the databases last.
    while IFS=$'\t' read -r name path; do
        [[ $name == simurvan-"$r".* ]] && continue
        upload "$rid" "$name" "$path"
    done <"$exp"
    while IFS=$'\t' read -r name path; do
        [[ $name == simurvan-"$r".* ]] || continue
        upload "$rid" "$name" "$path"
    done <"$exp"
    assets=$(pages "$API/releases/$rid/assets")
    compare "$assets" all "$exp" || die "$tag: the uploaded assets are not the local files; left as a draft"
    gh_api PATCH "$API/releases/$rid" -d '{"draft": false, "make_latest": "false"}' >/dev/null
    say "$tag: published, $n assets"
    rm -f -- "$exp"
}

for r in $AARCH64_REPOS; do
    [[ -d $W/repo/$r ]] || continue
    publish_repo "$r"
done
