#!/usr/bin/env bash
# Signed ISO releases (ADR 0025, decision 2; ADR 0174).
#
#   release-iso.sh sign ISO              write ISO.sha256 and ISO.sig (the
#                                        release key, RELEASE_PRIMARY_FPR,
#                                        from the gpg keyring), then verify
#   release-iso.sh verify ISO            check ISO.sha256, ISO.sig and the
#                                        medium manifest inside the ISO
#                                        against the release key
#   IA_ACCESS_KEY=... IA_SECRET_KEY=... release-iso.sh archive TAG ISO
#                                        verify, then put the ISO on
#                                        archive.org as the item
#                                        simurvan-<TAG without v> and check
#                                        what archive.org then serves
#   GH_TOKEN=... release-iso.sh publish OWNER/REPO TAG ISO
#                                        verify, check archive.org holds
#                                        the ISO, then attach ISO.sha256,
#                                        ISO.sig and ISO.download.md (where
#                                        the ISO is) to the release TAG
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
# The ISO itself is on archive.org, not GitHub (ADR 0174): GitHub refuses
# a release file of 2 GiB or more. Its item is simurvan-<version> (tag
# v0.1.0-alpha.1: simurvan-0.1.0-alpha.1), its file the ISO's own name, so
# the download is https://archive.org/download/<item>/<ISO name>. The
# upload is tried IA_TRIES times, waiting longer each time; archive.org
# must then list the file with the ISO's size, MD5 and SHA-1, and its
# download must be the ISO's size and SHA-256, or the job fails and the
# GitHub release is not made. A file already there with the same bytes is
# left as it is (a run again); with other bytes, it stops (never replaced).
# The keys go to curl in a header file only this run can read and are
# never printed. Integrity comes from the .sig on GitHub, not from the host.
#
# Release files are never replaced: an asset of the same name that is
# already there must be byte for byte the same (its size and GitHub's
# SHA-256 digest), else publishing stops. The release is a draft until
# every file is there, the signature uploaded last; every upload is checked
# against the local file afterwards.
# PUBLISH_API and PUBLISH_UPLOADS point it at a stand-in for GitHub, IA_S3
# and IA_WEB at one for archive.org, and RELEASE_KEYFILE with
# RELEASE_KEY_FPR at a test key (tests/release_iso_test.sh); workflows set
# none of them.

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
# archive.org (ADR 0174): its S3-like upload endpoint, and the site that
# serves an item's metadata and downloads.
IA_S3=${IA_S3:-https://s3.us.archive.org}
IA_WEB=${IA_WEB:-https://archive.org}
IA_COLLECTION=${IA_COLLECTION:-open_source_software}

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

# --- archive.org (ADR 0174) ---------------------------------------------

# n_of NAME DEFAULT MIN MAX: the whole number the variable NAME holds, or
# DEFAULT when it is unset; anything else stops.
n_of() {
    local v=${!1:-$2}
    if ! [[ $v =~ ^[0-9]{1,6}$ ]] || ((10#$v < $3 || 10#$v > $4)); then
        die "$1 must be a whole number from $3 to $4"
    fi
    printf '%s\n' "$((10#$v))"
}

ia_settings() {
    IA_TRIES=$(n_of IA_TRIES 5 1 10)      # tries of each request
    IA_BACKOFF=$(n_of IA_BACKOFF 30 0 600) # s before try 2; doubles each try, at most 600 s
    IA_WAIT=$(n_of IA_WAIT 3600 0 21600)  # s archive.org may take to list an upload
    IA_POLL=$(n_of IA_POLL 30 0 600)      # s between two looks at it
}

# nap TRY: the wait after try TRY failed.
nap() {
    local s=$((IA_BACKOFF << ($1 - 1)))
    ((s > 600)) && s=600
    say "trying again in $s s" >&2
    sleep "$s"
}

# ia_item TAG: the archive.org item of release TAG.
ia_item() {
    local id=simurvan-${1#v}
    [[ $id =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]] || die "$id: not an archive.org identifier"
    printf '%s\n' "$id"
}

# ia_url TAG ISO: where archive.org serves the ISO of release TAG.
ia_url() { printf '%s/download/%s/%s\n' "$IA_WEB" "$(ia_item "$1")" "$(basename -- "$2")"; }

# ia_sums ISO: SIZE, MD5, SHA1 and SHA256 of ISO, what archive.org reports
# of a file (size, md5, sha1) and what its .sha256 says.
ia_sums() {
    SIZE=$(stat -c %s -- "$1")
    MD5=$(md5sum -- "$1" | cut -d' ' -f1)
    SHA1=$(sha1sum -- "$1" | cut -d' ' -f1)
    SHA256=$(sha256sum -- "$1" | cut -d' ' -f1)
}

# ia_state ID NAME: what item ID holds under NAME, against ia_sums: absent
# (no such item or file), pending (listed, not yet hashed), same, or other.
# A read that fails is tried IA_TRIES times, then stops.
ia_state() {
    local id=$1 name=$2 try code
    for ((try = 1; ; try++)); do
        code=$(curl -sS -o "$TMP/meta.json" -w '%{http_code}' --max-time 120 "$IA_WEB/metadata/$id" 2>"$TMP/meta.err") || code=000
        [[ $code == 200 ]] && jq -e 'type == "object"' "$TMP/meta.json" >/dev/null 2>&1 && break
        ((try < IA_TRIES)) || die "archive.org: cannot read the metadata of $id (HTTP $code $(head -c 200 "$TMP/meta.err"))"
        nap "$try"
    done
    jq -r --arg n "$name" --arg s "$SIZE" --arg m "$MD5" --arg h "$SHA1" '
        [(.files // [])[] | select(.name == $n)] | first as $f
        | if $f == null then "absent"
          elif ($f.size // "" | tostring) != $s then "other"
          elif ($f.md5 // "") == "" then "pending"
          elif $f.md5 == $m and (($f.sha1 // $h) == $h) then "same"
          else "other" end' "$TMP/meta.json"
}

# ia_served URL: archive.org's download of URL is SIZE bytes (HEAD) and,
# with "all", SHA256 (the whole download). Tried IA_TRIES times.
ia_served() {
    local url=$1 all=${2:-} try len got
    for ((try = 1; ; try++)); do
        len=$(curl -fsSIL --max-time 120 "$url" 2>/dev/null | tr -d '\r' |
            awk 'tolower($1) == "content-length:" { v = $2 } END { print v }') || len=
        if [[ $len == "$SIZE" ]]; then
            [[ -z $all ]] && return 0
            if got=$(curl -fsSL --speed-limit 102400 --speed-time 120 "$url" | sha256sum | cut -d' ' -f1) &&
                [[ $got == "$SHA256" ]]; then
                return 0
            fi
            say "the download of $url has SHA-256 ${got:-none}, not $SHA256"
        else
            say "$url: ${len:-no} Content-Length, not the $SIZE bytes of the ISO"
        fi
        ((try < IA_TRIES)) || return 1
        nap "$try"
    done
}

archive() {
    local tag=$1 iso=$2 id name url try code st deadline
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "$tag: not a release tag (vX.Y.Z)"
    # Explicit before anything else: the keys are the release environment's
    # secrets (ADR 0174), never printed, only checked for their shape.
    [[ -n ${IA_ACCESS_KEY:-} ]] || die "the IA_ACCESS_KEY secret is missing (an archive.org S3 key, in the release environment)"
    [[ -n ${IA_SECRET_KEY:-} ]] || die "the IA_SECRET_KEY secret is missing (an archive.org S3 key, in the release environment)"
    [[ $IA_ACCESS_KEY =~ ^[A-Za-z0-9]+$ ]] || die "IA_ACCESS_KEY is not an archive.org key (letters and digits)"
    [[ $IA_SECRET_KEY =~ ^[A-Za-z0-9]+$ ]] || die "IA_SECRET_KEY is not an archive.org key (letters and digits)"
    ia_settings
    verify "$iso"
    id=$(ia_item "$tag") name=$(basename -- "$iso") url=$(ia_url "$tag" "$iso")
    ia_sums "$iso"

    st=$(ia_state "$id" "$name")
    case $st in
        same) say "$id/$name: already on archive.org, the same bytes" ;;
        other) die "archive.org's $id already has a different $name; it is never replaced" ;;
        pending) say "$id/$name: on archive.org, still being processed" ;;
        absent)
            # One header per line, read by curl from a file only this run
            # can read: the keys are in no command line and no log.
            (
                umask 077
                printf 'authorization: LOW %s:%s\n' "$IA_ACCESS_KEY" "$IA_SECRET_KEY"
                printf '%s\n' 'x-archive-auto-make-bucket: 1' 'x-archive-queue-derive: 0' \
                    "x-archive-size-hint: $SIZE" "Content-MD5: $MD5" \
                    'x-archive-meta-mediatype: software' "x-archive-meta-collection: $IA_COLLECTION" \
                    "x-archive-meta-title: Simurvan $tag installer ISO" 'x-archive-meta-creator: Simurlabs' \
                    'x-archive-meta-licenseurl: https://www.gnu.org/licenses/gpl-3.0.html' \
                    "x-archive-meta-source: https://github.com/simurlabs/os/releases/tag/$tag" \
                    "x-archive-meta-description: The installer ISO of Simurvan $tag. Check it with $name.sha256 and $name.sig from https://github.com/simurlabs/os/releases/tag/$tag (docs/INSTALL.md): the signature by Simurvan's release key, not this host, is what makes it Simurvan's."
            ) >"$TMP/ia-headers"
            for ((try = 1; ; try++)); do
                say "uploading $name to archive.org as $id (try $try of $IA_TRIES)"
                # A 307 to another archive.org S3 host is followed with
                # the header (https only), as archive.org's docs ask.
                code=$(curl -sS -o "$TMP/put.out" -w '%{http_code}' -X PUT --upload-file "$iso" \
                    -H @"$TMP/ia-headers" -L --location-trusted --proto-redir =https,http \
                    --speed-limit 102400 --speed-time 120 "$IA_S3/$id/$name" 2>"$TMP/put.err") || code=000
                case $code in
                    2??) break ;;
                    401 | 403) die "archive.org refused the upload to $id (HTTP $code): the IA keys are wrong, or the item $id belongs to another account" ;;
                    000 | 408 | 429 | 5??) say "the upload failed (HTTP $code $(sed -n 's:.*<Code>\(.*\)</Code>.*:\1:p' "$TMP/put.out" | head -n1)$(head -c 200 "$TMP/put.err"))" ;;
                    *) die "archive.org refused the upload to $id (HTTP $code $(sed -n 's:.*<Message>\(.*\)</Message>.*:\1:p' "$TMP/put.out" | head -n1))" ;;
                esac
                ((try < IA_TRIES)) || die "the upload of $name to archive.org failed $IA_TRIES times; nothing is published, run again"
                nap "$try"
                # A try that failed may still have landed.
                st=$(ia_state "$id" "$name")
                [[ $st == other ]] && die "archive.org's $id now holds a different $name; it is never replaced"
                [[ $st == same ]] && { say "$id/$name: on archive.org after all"; break; }
            done
            rm -f -- "$TMP/ia-headers"
            ;;
        *) die "archive.org: cannot tell what $id holds ($st)" ;;
    esac

    # archive.org lists an upload once its catalog has taken it in.
    deadline=$((SECONDS + IA_WAIT))
    while :; do
        st=$(ia_state "$id" "$name")
        [[ $st == same ]] && break
        [[ $st == other ]] && die "archive.org's $id lists $name with other bytes than the ISO (size, MD5 or SHA-1)"
        ((SECONDS < deadline)) ||
            die "archive.org has not listed $name in $id with its hashes after $IA_WAIT s ($st); nothing is published, run again to finish (a file already there is kept)"
        sleep "$IA_POLL"
    done
    say "$id/$name: archive.org lists it with the ISO's size, MD5 and SHA-1"
    ia_served "$url" all || die "$url does not serve the ISO (size and SHA-256); nothing is published"
    say "archived: $url ($SIZE bytes, SHA-256 $SHA256)"
}

# ia_public TAG ISO: archive.org holds the ISO of TAG with its bytes, read
# without a key (the publish job holds none).
ia_public() {
    local id name st
    id=$(ia_item "$1") name=$(basename -- "$2")
    ia_sums "$2"
    st=$(ia_state "$id" "$name")
    [[ $st == same ]] ||
        die "$name is not on archive.org as $id with the ISO's bytes ($st); the archive job puts it there first, nothing is published"
    ia_served "$(ia_url "$1" "$2")" || die "$(ia_url "$1" "$2") does not serve the ISO's size; nothing is published"
}

# download_note TAG ISO OUT: OUT, the release file that says where the ISO
# is and how to check it.
download_note() {
    local tag=$1 name url
    name=$(basename -- "$2") url=$(ia_url "$tag" "$2")
    cat >"$3" <<EOF
# $name

The installer ISO of Simurvan $tag is on archive.org, as GitHub refuses a
release file of 2 GiB or more (ADR 0174):

$url

- Size: $SIZE bytes
- SHA-256: $SHA256

Check it with $name.sha256 and $name.sig from this GitHub release before
you write it to a stick, as docs/INSTALL.md says. The signature by
Simurvan's release key, not the host, is what makes it Simurvan's.
EOF
}

# release_body TAG ISO: the release notes.
release_body() {
    local name url
    name=$(basename -- "$2") url=$(ia_url "$1" "$2")
    printf '%s\n' "Download the installer ISO from archive.org (GitHub refuses release files of 2 GiB or more, ADR 0174):" "" \
        "$url" "" \
        "Then check it with $name.sha256 and $name.sig from this release, as docs/INSTALL.md says: the signature by Simurvan's release key, not the host, is what makes it Simurvan's. $name.download.md holds the same link."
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
    local repo=$1 tag=$2 iso=$3 release f name id note body
    [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "$repo: not OWNER/REPO"
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || die "$tag: not a release tag (vX.Y.Z)"
    [[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
    ia_settings
    verify "$iso"
    # No release without the ISO it points to (ADR 0174).
    ia_public "$tag" "$iso"
    API=${PUBLISH_API:-https://api.github.com}/repos/$repo
    UPLOADS=${PUBLISH_UPLOADS:-https://uploads.github.com}/repos/$repo
    note=$TMP/$(basename -- "$iso").download.md
    download_note "$tag" "$iso" "$note"
    body=$(release_body "$tag" "$iso")

    # A new release is made as a draft and made public only once the
    # ISO's .download.md, .sha256 and .sig are all there with the right
    # bytes (audit RX-CI-10). A draft an earlier run left is finished,
    # keeping what it already holds.
    release=$(gh_api GET "$API/releases/tags/$tag" 2>/dev/null || true)
    if [[ -z $release ]]; then
        release=$(all_releases | jq -c --arg t "$tag" '[.[] | select(.draft and .tag_name == $t)] | first // empty')
        if [[ -n $release ]]; then
            say "finishing the $tag draft an earlier run left"
        else
            say "creating the $tag release as a draft"
            release=$(gh_api POST "$API/releases" -d "$(jq -n --arg t "$tag" --arg b "$body" \
                '{tag_name: $t, name: ("Simurvan " + $t), prerelease: ($t | startswith("v0.")), draft: true, body: $b}')")
        fi
    fi
    rid=$(jq -r .id <<<"$release")
    [[ $rid =~ ^[0-9]+$ ]] || die "no release id for $tag"
    current=$(assets)

    # The ISO is not a GitHub release file (ADR 0174); the signature goes
    # up last. Nothing is replaced: a name already there must be these
    # very bytes.
    files=("$note" "$iso.sha256" "$iso.sig")
    for f in "${files[@]}"; do
        name=$(basename -- "$f")
        if jq -e --arg n "$name" 'any(.[]; .name == $n)' <<<"$current" >/dev/null && ! same "$name" "$f"; then
            die "$tag already has a different $name; release files are never replaced"
        fi
    done

    for f in "${files[@]}"; do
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
        gh_api PATCH "$API/releases/$rid" -d "$(jq -n --arg b "$body" '{draft: false, body: $b}')" >/dev/null ||
            die "$tag holds all three files but could not be made public; run again to finish"
    fi
    say "published $tag: $(basename -- "$note"), .sha256, .sig; the ISO is $(ia_url "$tag" "$iso")"
}

case ${1:-} in
    sign) [[ $# -eq 2 ]] || die "usage: release-iso.sh sign ISO"; sign "$2" ;;
    verify) [[ $# -eq 2 ]] || die "usage: release-iso.sh verify ISO"; verify "$2" ;;
    archive) [[ $# -eq 3 ]] || die "usage: release-iso.sh archive TAG ISO"; archive "$2" "$3" ;;
    publish) [[ $# -eq 4 ]] || die "usage: release-iso.sh publish OWNER/REPO TAG ISO"; publish "$2" "$3" "$4" ;;
    *) die "usage: release-iso.sh sign ISO | verify ISO | archive TAG ISO | publish OWNER/REPO TAG ISO" ;;
esac
