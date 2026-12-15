#!/usr/bin/env bash
# Signed ISO releases (ADR 0025, decision 2).
#
#   release-iso.sh sign ISO              write ISO.sha256 and ISO.sig (the
#                                        release key, RELEASE_PRIMARY_FPR,
#                                        from the gpg keyring), then verify
#   release-iso.sh verify ISO            check ISO.sha256, ISO.sig and the
#                                        medium manifest inside the ISO
#                                        against the release key
#   GH_TOKEN=... release-iso.sh publish OWNER/REPO TAG ISO
#                                        verify, then attach the three files
#                                        to the release TAG of OWNER/REPO
#
# Only a release build is signed or published (ADR 0037): the ISO's
# simurvan/build-profile must say compression=release, and the signed
# medium manifest must name that very file.
#
# Trust comes only from packaging/simurvan-keyring/release.asc and the
# fingerprint packaging/repo.conf names for it (RELEASE_PRIMARY_FPR, ADR
# 0145; the repository's keys sign packages, not ISOs): a signature by any
# other key, or a key file that does not hold exactly that key, is refused. Inside the
# ISO, simurvan/medium.sha256 (ADR 0025, decision 1) must be signed by the
# same key, so a released ISO never trusts a throwaway key.
#
# Release files are never replaced: an asset of the same name that is
# already there must be byte for byte the same (its size and GitHub's
# SHA-256 digest), else publishing stops. The ISO goes up first and its
# signature last, so a signature is never published without what it signs;
# every upload is checked against the local file afterwards.
# PUBLISH_API and PUBLISH_UPLOADS point it at a stand-in for GitHub, and
# RELEASE_KEYFILE with RELEASE_KEY_FPR at a test key
# (tests/release_iso_test.sh); workflows set none of them.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
KEYFILE=$HERE/simurvan-keyring/release.asc
FPR=$RELEASE_PRIMARY_FPR
# Tests only: another key file and the fingerprint it must hold, together.
# (Which is why repo.conf's name for the release key is not RELEASE_KEY_FPR.)
if [[ -n ${RELEASE_KEYFILE:-}${RELEASE_KEY_FPR:-} ]]; then
    [[ -n ${RELEASE_KEYFILE:-} && -n ${RELEASE_KEY_FPR:-} ]] ||
        { printf 'release-iso: RELEASE_KEYFILE and RELEASE_KEY_FPR go together\n' >&2; exit 1; }
    KEYFILE=$RELEASE_KEYFILE FPR=$RELEASE_KEY_FPR
fi
MANIFEST=simurvan/medium.sha256
# How the ISO was built (iso/build.sh, ADR 0037): only release is signed.
PROFILE=simurvan/build-profile
# GitHub refuses release assets of 2 GiB and more.
ASSET_MAX=$(( (2 << 30) - 1 ))

die() { printf 'release-iso: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

iso_ok() { # iso_ok ISO: an existing file with a release name
    local iso=$1 name
    [[ -f $iso && ! -L $iso ]] || die "$iso: no such file"
    name=$(basename -- "$iso")
    [[ $name =~ ^simurvan-[0-9]{4}\.[0-9]{2}\.[0-9]{2}-x86_64\.iso$ ]] ||
        die "$name: not an ISO name iso/build.sh writes (simurvan-YYYY.MM.DD-x86_64.iso)"
}

# The public keyring gpgv trusts: the release key alone, checked to be it.
# Sets KR.
KR=
trust() {
    local fprs
    [[ -n $KR ]] && return
    [[ $FPR =~ ^[0-9A-F]{40}$ ]] || die "RELEASE_PRIMARY_FPR in repo.conf is not a fingerprint"
    gpg --batch --quiet --dearmor <"$KEYFILE" >"$TMP/trusted.gpg" 2>/dev/null || die "$KEYFILE: not an OpenPGP key"
    fprs=$(gpg --batch --with-colons --show-keys "$TMP/trusted.gpg" 2>/dev/null |
        awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }')
    [[ $fprs == "$FPR" ]] ||
        die "$KEYFILE holds ${fprs//$'\n'/ } but repo.conf names $FPR (exactly one key, that one)"
    KR=$TMP/trusted.gpg
}

# signed_by WHAT SIG DATA: SIG is one good signature of DATA, by a key
# neither expired nor revoked (packaging/signature.sh, audit RV-CI-6),
# whose primary key is the release key; WHAT names it in the error.
signed_by() {
    local what=$1 sig=$2 data=$3 status fpr
    trust
    [[ -s $sig ]] || die "$what: the signature is missing"
    if ! status=$(gpgv --status-fd 1 --keyring "$KR" "$sig" "$data" 2>/dev/null); then
        die "$what: not a valid signature by $FPR"
    fi
    fpr=$(sig_signer "$status") || die "$what: $fpr, not one good signature by $FPR"
    [[ $fpr == "$FPR" ]] || die "$what: signed by $fpr, not $FPR"
}

verify() {
    local iso=$1 dir name want got line
    iso_ok "$iso"
    dir=$(dirname -- "$iso") name=$(basename -- "$iso")
    [[ $(stat -c %s -- "$iso") -le $ASSET_MAX ]] || die "$name: 2 GiB or more, GitHub refuses it as a release file"

    # ISO.sha256: one line, sha256sum's format, naming the ISO by its name.
    [[ -s $iso.sha256 ]] || die "$name.sha256: missing"
    [[ $(wc -l <"$iso.sha256") -eq 1 ]] || die "$name.sha256: not exactly one line"
    line=$(<"$iso.sha256")
    [[ $line =~ ^([0-9a-f]{64})\ \ (.+)$ && ${BASH_REMATCH[2]} == "$name" ]] ||
        die "$name.sha256: not '<sha256>  $name'"
    want=${BASH_REMATCH[1]}
    got=$(sha256sum -- "$iso" | cut -d' ' -f1)
    [[ $got == "$want" ]] || die "$name: SHA-256 $got, not the $want of $name.sha256"
    (cd -- "$dir" && sha256sum --quiet --strict -c -- "$name.sha256" >/dev/null) ||
        die "$name.sha256: sha256sum -c fails"

    # ISO.sig: a detached signature of the ISO itself.
    signed_by "$name.sig" "$iso.sig" "$iso"

    # The medium manifest inside the ISO: signed by the same key.
    rm -rf -- "$TMP/medium" && mkdir -p -- "$TMP/medium"
    bsdtar -xf "$iso" -C "$TMP/medium" "$MANIFEST" "$MANIFEST.sig" 2>/dev/null ||
        die "$name: no $MANIFEST with its signature inside (not built by iso/build.sh with ADR 0025?)"
    signed_by "$name: its $MANIFEST" "$TMP/medium/$MANIFEST.sig" "$TMP/medium/$MANIFEST"
    release_build "$iso" "$TMP/medium/$MANIFEST"
    say "$name: SHA-256 and signature good, medium manifest signed, all by $FPR; a release build"
}

# release_build ISO [MANIFEST]: the ISO's build profile says release (ADR
# 0037); with MANIFEST (already verified), that manifest names this file.
release_build() {
    local iso=$1 manifest=${2:-} name d want comp
    name=$(basename -- "$iso")
    d=$TMP/profile
    rm -rf -- "$d" && mkdir -p -- "$d"
    bsdtar -xf "$iso" -C "$d" "$PROFILE" 2>/dev/null && [[ -f $d/$PROFILE ]] ||
        die "$name: no $PROFILE inside (not built by iso/build.sh with ADR 0037); only a release build is signed"
    if [[ -n $manifest ]]; then
        want=$(awk -v p="$PROFILE" '$2 == p { print $1; exit }' "$manifest")
        [[ -n $want && $(sha256sum -- "$d/$PROFILE" | cut -d' ' -f1) == "$want" ]] ||
            die "$name: its $PROFILE is not the one its signed $MANIFEST names"
    fi
    comp=$(sed -n 's/^compression=//p' "$d/$PROFILE" | head -n1)
    [[ $comp == release ]] ||
        die "$name: a ${comp:-unnamed} build ($PROFILE); only a release build is signed or published (ADR 0037)"
}

sign() {
    local iso=$1 dir name
    iso_ok "$iso"
    dir=$(dirname -- "$iso") name=$(basename -- "$iso")
    gpg --batch --list-secret-keys "$FPR" >/dev/null 2>&1 ||
        die "the secret half of $FPR is not in the gpg keyring (packaging/import-signing-key.sh)"
    release_build "$iso"
    rm -f -- "$iso.sha256" "$iso.sig"
    (cd -- "$dir" && sha256sum -- "$name" >"$name.sha256")
    gpg --batch --quiet --yes --local-user "$FPR" --detach-sign --output "$iso.sig" -- "$iso" ||
        die "cannot sign $name"
    verify "$iso"
}

# --- GitHub ---------------------------------------------------------------

gh_api() { # gh_api METHOD URL [curl args...]
    local m=$1 u=$2
    shift 2
    curl -fsS -X "$m" -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@" "$u"
}

assets() { # every asset of release $rid, all pages
    local page=1 batch out='[]'
    while :; do
        batch=$(gh_api GET "$API/releases/$rid/assets?per_page=100&page=$page")
        [[ $(jq length <<<"$batch") -gt 0 ]] || break
        out=$(jq -s 'add' <(printf '%s' "$out") <(printf '%s' "$batch"))
        page=$((page + 1))
    done
    printf '%s\n' "$out"
}

# same NAME FILE: the release has NAME, uploaded, with FILE's size and SHA-256.
same() {
    local a size digest
    a=$(jq -c --arg n "$1" '[.[] | select(.name == $n)] | first // empty' <<<"$current")
    [[ -n $a ]] || return 1
    size=$(stat -c %s -- "$2")
    digest=sha256:$(sha256sum -- "$2" | cut -d' ' -f1)
    jq -e --argjson s "$size" --arg d "$digest" \
        '.state == "uploaded" and .size == $s and .digest == $d' <<<"$a" >/dev/null
}

all_releases() { # every release of $API, all pages (a draft is listed only here)
    local page=1 batch out='[]'
    while :; do
        batch=$(gh_api GET "$API/releases?per_page=100&page=$page")
        [[ $(jq length <<<"$batch") -gt 0 ]] || break
        out=$(jq -s 'add' <(printf '%s' "$out") <(printf '%s' "$batch"))
        page=$((page + 1))
    done
    printf '%s\n' "$out"
}

publish() {
    local repo=$1 tag=$2 iso=$3 release f name id
    [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "$repo: not OWNER/REPO"
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "$tag: not a release tag (vX.Y.Z)"
    [[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
    verify "$iso"
    API=${PUBLISH_API:-https://api.github.com}/repos/$repo
    UPLOADS=${PUBLISH_UPLOADS:-https://uploads.github.com}/repos/$repo

    # A new release is made as a draft and made public only once the ISO,
    # its .sha256 and its .sig are all there with the right bytes, so no
    # one is offered an ISO without its signature (audit RX-CI-10). A draft
    # an earlier run left is finished, keeping what it already holds.
    release=$(gh_api GET "$API/releases/tags/$tag" 2>/dev/null || true)
    if [[ -z $release ]]; then
        release=$(all_releases | jq -c --arg t "$tag" '[.[] | select(.draft and .tag_name == $t)] | first // empty')
        if [[ -n $release ]]; then
            say "finishing the $tag draft an earlier run left"
        else
            say "creating the $tag release as a draft"
            release=$(gh_api POST "$API/releases" -d "$(jq -n --arg t "$tag" \
                '{tag_name: $t, name: ("Simurvan " + $t), prerelease: ($t | startswith("v0.")), draft: true,
                  body: "The installer ISO, its SHA-256 and its signature: docs/INSTALL.md says how to check both."}')")
        fi
    fi
    rid=$(jq -r .id <<<"$release")
    [[ $rid =~ ^[0-9]+$ ]] || die "no release id for $tag"
    current=$(assets)

    # Nothing is replaced: a name already there must be these very bytes.
    for f in "$iso" "$iso.sha256" "$iso.sig"; do
        name=$(basename -- "$f")
        if jq -e --arg n "$name" 'any(.[]; .name == $n)' <<<"$current" >/dev/null && ! same "$name" "$f"; then
            die "$tag already has a different $name; release files are never replaced"
        fi
    done

    for f in "$iso" "$iso.sha256" "$iso.sig"; do
        name=$(basename -- "$f")
        if same "$name" "$f"; then
            say "$name: already published, the same bytes"
            continue
        fi
        say "uploading $name"
        if ! gh_api POST "$UPLOADS/releases/$rid/assets?name=$name" \
            -H 'Content-Type: application/octet-stream' --data-binary "@$f" >/dev/null; then
            # A failed upload may leave a broken asset; remove only that.
            current=$(assets)
            id=$(jq -r --arg n "$name" '[.[] | select(.name == $n and .state != "uploaded")] | first | .id // empty' <<<"$current")
            [[ -n $id ]] && gh_api DELETE "$API/releases/assets/$id" >/dev/null || true
            die "uploading $name failed; run again to finish (nothing published is replaced)"
        fi
        current=$(assets)
        same "$name" "$f" || die "$name: GitHub holds other bytes, or another name, than the file uploaded"
    done
    if [[ $(jq -r '.draft // false' <<<"$release") == true ]]; then
        gh_api PATCH "$API/releases/$rid" -d '{"draft": false}' >/dev/null ||
            die "$tag holds all three files but could not be made public; run again to finish"
    fi
    say "published $tag: $(basename -- "$iso"), .sha256, .sig"
}

case ${1:-} in
    sign) [[ $# -eq 2 ]] || die "usage: release-iso.sh sign ISO"; sign "$2" ;;
    verify) [[ $# -eq 2 ]] || die "usage: release-iso.sh verify ISO"; verify "$2" ;;
    publish) [[ $# -eq 4 ]] || die "usage: release-iso.sh publish OWNER/REPO TAG ISO"; publish "$2" "$3" "$4" ;;
    *) die "usage: release-iso.sh sign ISO | verify ISO | publish OWNER/REPO TAG ISO" ;;
esac
