#!/usr/bin/env bash
# Publish packages to a channel of the simurvan repository: a GitHub release
# of $REPO_GITHUB (packaging/repo.conf) whose tag is the channel name.
#
#   GH_TOKEN=... KEY_FPR=... packaging/publish-github.sh CHANNEL PACKAGE...
#   EXACT=1 KEEP_SIGS=1 ...   (promotion: exactly these files, their own .sig)
#
# The current database is downloaded and checked against its signature,
# the packages are signed and added (packaging/make-repo.sh), then uploaded:
# packages first, the database last, so the published database never names
# a package that is not there yet. Package files neither this database
# nor the previous one names are deleted afterwards. GH_TOKEN needs Contents: write on
# $REPO_GITHUB and nothing else.
#
# What is built on is the release's own database asset, read through the
# API by its id: never the public download link, which can serve the
# previous database for minutes after a publish, and never "no database"
# because a download failed (audit SH-2). A database that cannot be read
# stops the publish; so does a release that holds packages but no
# database, and a database another publish replaced while this one was
# building (its id and updated_at are checked again before anything is
# uploaded), and the clean-up runs only while the database is still the
# one this publish uploaded. Nothing is uploaded or removed in any of
# these cases.
#
# A channel is a pacman repository, not a release of Simurvan: a release
# this script creates is never marked "latest" (GitHub marks a new release
# latest unless told otherwise), and one that exists is left as it is.
# PUBLISH_COMMIT=SHA (ADR 0307): when the current database already holds
# [simurvan]'s package of that commit, nothing is published and it ends well.
#
# PUBLISH_API, PUBLISH_UPLOADS and PUBLISH_REPO_URL point it at a stand-in
# for GitHub (tests/publish_github_test.sh).
#
# [simurvan-nonfree] (ADR 0043): CHANNEL-nonfree (testing-nonfree) is that
# repository's channel, its database named NONFREE_NAME, and it takes the
# packages of NONFREE_PACKAGES only; every other channel (candidates too,
# which feeds stable, which is mirrored) refuses them, by name and by a
# LicenseRef-* license, before anything is uploaded. GitHub is the only
# host of a -nonfree channel: no script copies it anywhere
# (packaging/mirror-sync.sh refuses it).
#
# Nothing is signed or uploaded unless packaging/check-packages.sh takes
# every package: its file name is what its .PKGINFO says, its name one this
# checkout's recipes build, and a simurvan-keyring this publish signs is
# this checkout's (audit RV-CI-1). PUBLISH_RECIPES is passed on to it.
#
# Nothing is uploaded unless the keyrings machines hold take what this
# publish signs (ADR 0145, docs/KEY-ROTATION.md; packaging/
# keyring-accepts.sh): the database, its files list and every package
# added, each signature checked against the simurvan-keyring the channel
# serves now (what a machine updating from it holds when it reads the new
# database) and against the one the new database names (what a machine
# installed from it, or that takes it, ends with). A -nonfree channel is
# checked against its [simurvan] channel's keyring. An EXACT=1 publish
# (stable, from its lock) must name a keyring. This holds for KEEP_SIGS=1 too:
# a lock whose keyring does not trust the key that signs the database
# (stable's lock naming a keyring from before the key change) is refused,
# and so is a signing subkey the keyring the channel serves does not hold
# yet (NO_PUBKEY on every machine: ship its public half first).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
die() { printf 'publish: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

CHANNEL=${1:?CHANNEL}
shift
# aarch64 has its own channels (ADR 0018); candidates is x86_64 only for now.
NONFREE_CHANNEL=0
if [[ $CHANNEL == *"$NONFREE_SUFFIX" && " $NONFREE_CHANNELS " == *" ${CHANNEL%"$NONFREE_SUFFIX"} "* ]]; then
    NONFREE_CHANNEL=1
elif ! [[ $CHANNEL =~ ^(testing|rc|stable|candidates|testing-aarch64|rc-aarch64|stable-aarch64)$ ]]; then
    die "unknown channel: $CHANNEL"
fi
# Which repository each package may go to (ADR 0043), before anything else.
pkg_name() { # pkg_name FILE: NAME of NAME-VER-REL-ARCH.pkg.tar.*
    local b
    b=$(basename -- "$1")
    b=${b%%.pkg.tar.*}
    b=${b%-*}
    b=${b%-*}
    printf '%s' "${b%-*}"
}
is_nonfree() { # is_nonfree FILE: named in NONFREE_PACKAGES, or a LicenseRef-* license
    local n lic
    n=$(pkg_name "$1")
    [[ " $NONFREE_PACKAGES " == *" $n "* ]] && return 0
    lic=$( (bsdtar -xOf "$1" .PKGINFO 2>/dev/null || tar -xOf "$1" .PKGINFO 2>/dev/null) | sed -n 's/^license = //p' || true)
    grep -q '^LicenseRef-' <<<"$lic"
}
# A name an asset cannot have as it is (audit SH-19): GitHub stores a
# file named with anything outside [A-Za-z0-9._-] (an epoch's ":", a "+"
# in a version) under another name than the database gives, and pacman
# then gets a 404. aarch64-snapshot.sh renames such files before the
# database is made; here they are refused before anything is uploaded.
for p in "$@"; do
    [[ $(basename -- "$p") =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] ||
        die "$(basename -- "$p"): GitHub renames a release asset with characters outside A-Z a-z 0-9 . _ - (an epoch's ':', a '+'), and pacman would not find it under the database's name; refusing it"
done
for p in "$@"; do
    if ((NONFREE_CHANNEL)); then
        [[ " $NONFREE_PACKAGES " == *" $(pkg_name "$p") "* ]] ||
            die "$(basename -- "$p") is not one of NONFREE_PACKAGES ($NONFREE_PACKAGES): it does not go into [$NONFREE_NAME]"
    elif is_nonfree "$p"; then
        die "$(basename -- "$p") is not free software: it goes into [$NONFREE_NAME] (CHANNEL$NONFREE_SUFFIX), never into $CHANNEL, which is mirrored (ADR 0043)"
    fi
done
# Each file is the package its name says and one this checkout builds, and
# a simurvan-keyring this publish signs is this checkout's (audit RV-CI-1),
# for every caller and channel.
"$HERE/check-packages.sh" "$CHANNEL" "$@"
# [simurvan]'s database name: the keyring a machine holds comes from there,
# also for a -nonfree channel.
MAIN_DB=$REPO_NAME
if ((NONFREE_CHANNEL)); then
    REPO_NAME=$NONFREE_NAME
    export DB_NAME=$NONFREE_NAME   # packaging/make-repo.sh names the database by it
fi
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
# Who may have signed what is already published or handed over: a key the
# repository trusts (SIG_TRUSTED_FPRS in tests), or the key this publish
# signs with. Each signature is held to packaging/signature.sh's rule, as
# gpg exits 0 for one by a key that has expired or is revoked.
trusted=${SIG_TRUSTED_FPRS:-$REPO_TRUSTED_FPRS}
if [[ -n ${KEY_FPR:-} ]]; then
    trusted+=" $(gpg --batch --with-colons --list-keys "$KEY_FPR" 2>/dev/null | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; exit }')"
fi
API=${PUBLISH_API:-https://api.github.com}/repos/$REPO_GITHUB
UPLOADS=${PUBLISH_UPLOADS:-https://uploads.github.com}/repos/$REPO_GITHUB
REPO_URL=${PUBLISH_REPO_URL:-$REPO_URL}

gh_api() { # gh_api METHOD URL [curl args...]
    local m=$1 u=$2
    shift 2
    curl -fsS -X "$m" -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@" "$u"
}

# The channel's release: read again on a dropped connection or a 5xx
# (curl's --retry), created only when GitHub says there is none (404).
# Any other answer stops the publish: taking it for "no release" made the
# create fail on the tag that is there (audit RX-CI-19).
release_out=$(mktemp)
code=$(curl -sS -o "$release_out" -w '%{http_code}' --retry 5 --retry-delay 2 \
    -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" "$API/releases/tags/$CHANNEL") ||
    { rm -f -- "$release_out"; die "could not reach GitHub for the $CHANNEL release"; }
release=$(<"$release_out")
rm -f -- "$release_out"
case $code in
200) ;;
404) release='' ;;
*) die "reading the $CHANNEL release: HTTP $code" ;;
esac
if [[ -z $release ]]; then
    say "creating the $CHANNEL release"
    release=$(gh_api POST "$API/releases" -d "$(jq -n --arg t "$CHANNEL" \
        '{tag_name: $t, name: ("simurvan " + $t), make_latest: "false",
          body: "pacman repository channel. Do not edit by hand: CI publishes here."}')")
fi
rid=$(jq -r .id <<<"$release")
[[ $rid =~ ^[0-9]+$ ]] || die "no release id for $CHANNEL"

all_assets() { # all_assets [RELEASE_ID]: every asset of the release (this channel's), all pages
    local rid=${1:-$rid} page=1 batch out='[]'
    while :; do
        batch=$(gh_api GET "$API/releases/$rid/assets?per_page=100&page=$page" --retry 5 --retry-all-errors)
        [[ $(jq length <<<"$batch") -gt 0 ]] || break
        out=$(jq -s 'add' <(printf '%s' "$out") <(printf '%s' "$batch"))
        page=$((page + 1))
    done
    printf '%s' "$out"
}
asset_id() { jq -r --arg n "$1" '.[] | select(.name == $n) | .id' <<<"$assets"; }
# asset_stamp NAME: "ID UPDATED_AT STATE" of NAME in $assets, empty if absent
asset_stamp() { jq -r --arg n "$1" '.[] | select(.name == $n) | "\(.id) \(.updated_at) \(.state)"' <<<"$assets"; }
# gh_download ID FILE: an asset's bytes through the API (GitHub answers 302
# to its storage; the token is not sent there). GitHub's release storage
# answers 500 at times (aarch64-snapshot.sh), so every error is tried again.
gh_download() {
    curl -fsSL --retry 5 --retry-all-errors -H "Authorization: Bearer $GH_TOKEN" \
        -H "Accept: application/octet-stream" -H "X-GitHub-Api-Version: 2022-11-28" \
        -o "$2" "${API}/releases/assets/$1"
}
assets=$(all_assets)
# A file that replaces an asset goes up under a staging name ("staged."
# and its own name, the extension kept) and takes the asset's place only
# once it is there: the old asset is deleted and the staged one renamed
# (PATCH .../releases/assets/ID, GitHub's "update a release asset"). An
# upload that fails leaves the channel as it was, never without the file
# or with half of it (audit SH-8); a staged file an earlier publish left
# behind is deleted first. The name is missing only between the delete
# and the rename, two API calls, not for a whole upload.
declare -A staged=()
post() { # post FILE NAME: uploaded under NAME, its asset id printed
    # Tried 3 times: an upload cut off by a 5xx or a dropped connection
    # can leave a half asset of that name, which is deleted before the
    # next try, as a second upload of a name already there is refused
    # (audit RX-CI-19). Any other answer stops at once.
    local try code out half
    out=$(mktemp)
    for try in 1 2 3; do
        code=$(curl -sS -o "$out" -w '%{http_code}' -X POST -H "Authorization: Bearer $GH_TOKEN" \
            -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" \
            -H "Content-Type: application/octet-stream" --data-binary "@$1" \
            "$UPLOADS/releases/$rid/assets?name=$(jq -rn --arg n "$2" '$n | @uri')") || code=000
        if [[ $code == 201 ]]; then
            jq -r .id <"$out"
            rm -f -- "$out"
            return 0
        fi
        if [[ $code != 000 && $code != 5[0-9][0-9] ]] || ((try == 3)); then break; fi
        printf 'publish: uploading %s: HTTP %s, try %d of 3\n' "$2" "$code" "$try" >&2
        half=$(all_assets | jq -r --arg n "$2" '.[] | select(.name == $n and .state != "uploaded") | .id')
        [[ -z $half ]] || gh_api DELETE "$API/releases/assets/$half" >/dev/null
        sleep "$try"
    done
    rm -f -- "$out"
    die "uploading $2: error: $code"
}
stage() { # stage FILE NAME: FILE uploaded, under NAME if there is none yet
    local id old
    id=$(asset_id "$2")
    if [[ -z $id ]]; then
        uploaded_id=$(post "$1" "$2")
        staged[$2]=''
        return 0
    fi
    # Package files are named by version, so one that is already there
    # is the same file: replacing it would only open a window in which
    # a client finds it missing. Databases are always replaced.
    if [[ ${EXACT:-} == 1 || $CHANNEL == candidates ]] && [[ $2 != "$REPO_NAME".db* && $2 != "$REPO_NAME".files* ]]; then
        say "kept $2 (already there)"
        staged[$2]=kept
        return 0
    fi
    old=$(asset_id "staged.$2")
    [[ -z $old ]] || gh_api DELETE "$API/releases/assets/$old" >/dev/null
    uploaded_id=$(post "$1" "staged.$2")
    [[ $uploaded_id =~ ^[0-9]+$ ]] || die "no asset id for the upload of $2"
    staged[$2]="$id $uploaded_id"
}
swap() { # swap NAME: a staged upload of NAME takes the old asset's place
    local id new
    if [[ -n ${staged[$1]} && ${staged[$1]} != kept ]]; then
        read -r id new <<<"${staged[$1]}"
        gh_api DELETE "$API/releases/assets/$id" >/dev/null
        gh_api PATCH "$API/releases/assets/$new" --retry 5 --retry-all-errors \
            -d "$(jq -n --arg n "$1" '{name: $n}')" >/dev/null ||
            die "$1 is uploaded as staged.$1 (asset $new) but could not be renamed: rename it to $1 on the $CHANNEL release"
    fi
    unset 'staged[$1]'
}
upload() { # upload FILE NAME
    local how
    stage "$1" "$2"
    how=${staged[$2]}
    swap "$2"
    [[ $how == kept ]] || say "uploaded $2"
}

# candidates (ADR 0013) is a store of exact files for promotion, not a
# pacman channel: the given packages and their own signatures, verified,
# added; nothing is signed, replaced or removed.
if [[ $CHANNEL == candidates ]]; then
    for p in "$@"; do
        b=$(basename -- "$p")
        sigerr=$(sig_verify "$p.sig" "$p" "$trusted") || die "$b: no valid signature next to it: $sigerr"
        upload "$p" "$b"
        upload "$p.sig" "$b.sig"
    done
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
repo=$work/repo
mkdir -p -- "$repo"
# The current database, if the channel has one. EXACT=1 (promotion, ADR
# 0013) starts from an empty database instead: the channel then serves
# exactly the packages given, and the clean-up below removes the rest.
db_stamp=''
if [[ ${EXACT:-} != 1 ]]; then
    db_stamp=$(asset_stamp "$REPO_NAME.db")
    if [[ -n $db_stamp ]]; then
        [[ $db_stamp == *" uploaded" ]] ||
            die "the $CHANNEL release's $REPO_NAME.db is not a finished upload ($db_stamp); refusing to build on it"
        for n in db files; do
            for s in "" .sig; do
                id=$(asset_id "$REPO_NAME.$n$s")
                [[ -n $id ]] || continue
                gh_download "$id" "$repo/$REPO_NAME.$n.tar.gz$s" ||
                    die "cannot download $REPO_NAME.$n$s (asset $id) of the $CHANNEL release; refusing to build without the published database"
            done
        done
    elif [[ $(jq length <<<"$assets") -gt 0 ]]; then
        die "the $CHANNEL release holds $(jq length <<<"$assets") files but no $REPO_NAME.db (a publish stopped half-way?); refusing to build a database of only these packages, which would drop every other one"
    fi
fi
if [[ -f $repo/$REPO_NAME.db.tar.gz ]]; then
    sigerr=$(sig_verify "$repo/$REPO_NAME.db.tar.gz.sig" "$repo/$REPO_NAME.db.tar.gz" "$trusted") ||
        die "the published $CHANNEL database does not match its signature ($sigerr); refusing to build on it"
fi
# PUBLISH_COMMIT (ADR 0307): the commit these packages were built from.
# When the current database, read above through the API (never the
# public link, which can be minutes old), already holds [simurvan]'s
# package of that commit, another run published it: nothing is uploaded
# and the publish ends well, instead of refusing the rebuild as "already
# published with other contents".
if [[ -n ${PUBLISH_COMMIT:-} && -f $repo/$REPO_NAME.db.tar.gz ]]; then
    if hit=$("$HERE/commit-published.sh" "$repo/$REPO_NAME.db.tar.gz" "$PUBLISH_COMMIT"); then
        printf '::notice::%s is in the %s database already: commit %s was published by another run; nothing to publish (ADR 0307)\n' "$hit" "$CHANNEL" "${PUBLISH_COMMIT:0:8}"
        exit 0
    else
        rc=$?
        ((rc == 1)) || die "cannot tell whether commit $PUBLISH_COMMIT is in the $CHANNEL database (commit-published.sh: $rc)"
    fi
fi

# A package file is named by its version and, once published, never
# changes: a rebuild of an unchanged version (the keyring, the snapshot
# package) would be other bytes under the same name, which a client that
# cached the first one rejects. Such packages are left as published.
contents() { "$HERE/channel-lock.sh" contents "$1"; }
NEVER_SAME_BYTES="simurvan-themes quickshell hyprland plymouth greetd simurvan-nvim yaru-icon-theme yay heroic-games-launcher"
if [[ -f $repo/$REPO_NAME.db.tar.gz ]]; then
    published=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print }')
    new=()
    for p in "$@"; do
        if grep -qxF -- "$(basename -- "$p")" <<<"$published"; then
            b=$(basename -- "$p")
            # Quickshell, Hyprland, Plymouth, greetd, simurvan-nvim and
            # yaru-icon-theme are built only when their version is not
            # published (packages.yml) and a rebuild is not the same
            # bytes: one rebuilt from a stale database keeps the published
            # file instead of stopping every package of this publish
            # (audit RX-CI-1).
            if [[ " $NEVER_SAME_BYTES " == *" $(pkg_name "$p") "* ]]; then
                printf '::notice::%s is already published; kept the published file (a rebuild is never the same bytes)\n' "$b"
                continue
            fi
            curl -fsSL --retry 3 -o "$work/published.pkg" "$REPO_URL/$CHANNEL/$b" ||
                die "$b is in the $CHANNEL database but cannot be downloaded"
            [[ $(contents "$work/published.pkg") == "$(contents "$p")" ]] ||
                die "$b is already published with other contents: bump its pkgrel (or pkgver)"
            say "kept $b (this version is already published, same contents)"
        else
            new+=("$p")
        fi
    done
    set -- "${new[@]}"
fi
# No package goes back a version (audit RX-CI-2): repo-add replaces the
# newer entry with a warning and the clean-up below would delete the newer
# file, as when "Re-run failed jobs" signs an older run's artifact after a
# newer run published. EXACT (stable: channel-lock.sh's own vercmp guard)
# is exempt; ALLOW_DOWNGRADE=1 lets a deliberate step back through.
if [[ -f $repo/$REPO_NAME.db.tar.gz && ${EXACT:-} != 1 && ${ALLOW_DOWNGRADE:-} != 1 ]]; then
    versions=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' |
        awk '/^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; print n "\t" $0 }')
    for p in "$@"; do
        info=$(bsdtar -xOf "$p" .PKGINFO) || die "$(basename -- "$p"): no .PKGINFO"
        n=$(awk -F' = ' '$1 == "pkgname" { print $2; exit }' <<<"$info")
        v=$(awk -F' = ' '$1 == "pkgver" { print $2; exit }' <<<"$info")
        old=$(awk -F'\t' -v n="$n" '$1 == n { print $2; exit }' <<<"$versions")
        [[ -n $old && $(vercmp "$v" "$old") -lt 0 ]] &&
            die "$n $v is older than the published $n $old; refusing to step the $CHANNEL channel back (ALLOW_DOWNGRADE=1 to mean it)"
    done
fi
# Packages no longer built (packaging/retired.txt) leave the database; the
# clean-up below then removes their files.
retired=0
if [[ -f $repo/$REPO_NAME.db.tar.gz ]]; then
    names=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' | awk '/^%NAME%$/ { getline; print }')
    while read -r r; do
        [[ -z $r || $r == \#* ]] && continue
        grep -qxF -- "$r" <<<"$names" || continue
        GPGKEY=$KEY_FPR repo-remove --sign --key "$KEY_FPR" "$repo/$REPO_NAME.db.tar.gz" "$r" >/dev/null ||
            die "cannot remove the retired $r from the $CHANNEL database"
        say "retired $r"
        retired=1
    done < <(sed 's/[[:space:]]*$//' "$HERE/retired.txt")
fi
if (($# == 0 && retired == 0)); then
    say "$CHANNEL: nothing new to publish"
    exit 0
fi
# The files the database built on names: kept by this publish's clean-up
# too, as the public link can serve that database for minutes yet.
prev_keep=
[[ ! -f $repo/$REPO_NAME.db.tar.gz ]] ||
    prev_keep=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print; print $0 ".sig" }')
# The database machines read now, before it is changed (built on, so its
# signature is checked above).
current_db=''
if [[ ${EXACT:-} != 1 && $NONFREE_CHANNEL == 0 && -f $repo/$REPO_NAME.db.tar.gz ]]; then
    cp -- "$repo/$REPO_NAME.db.tar.gz" "$work/current.db"
    current_db=$work/current.db
fi
(($# == 0)) || "$HERE/make-repo.sh" "$repo" "$@" >/dev/null

# ------------------------------------------------ the keyrings must take it
# keyring_in DB: the file name of the simurvan-keyring DB names, and its
# SHA-256 (empty when it names none).
keyring_in() {
    # Every member (a database holds desc files only; an empty one none),
    # read to the end: awk leaving early would fail tar under pipefail.
    tar -xzOf "$1" | awk '
        /^%FILENAME%$/ { getline; f = $0; n = ""; h = "" }
        /^%NAME%$/ { getline; n = $0 }
        /^%SHA256SUM%$/ { getline; h = $0 }
        n == "simurvan-keyring" && f != "" && h != "" && out == "" { out = f " " h }
        END { if (out != "") print out }'
}
# release_json CHANNEL: the channel's release, empty when there is none (404).
release_json() {
    local out code body
    out=$(mktemp)
    code=$(curl -sS -o "$out" -w '%{http_code}' --retry 5 --retry-delay 2 \
        -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" "$API/releases/tags/$1") ||
        { rm -f -- "$out"; die "could not reach GitHub for the $1 release"; }
    body=$(<"$out")
    rm -f -- "$out"
    case $code in
    200) printf '%s' "$body" ;;
    404) ;;
    *) die "reading the $1 release: HTTP $code" ;;
    esac
}
# fetch_asset ASSETS NAME FILE: the asset NAME of the list ASSETS, through
# the API; 1 when there is none.
fetch_asset() {
    local id
    id=$(jq -r --arg n "$2" '.[] | select(.name == $n) | .id' <<<"$1")
    [[ -n $id ]] || return 1
    gh_download "$id" "$3" || die "cannot download $2 (asset $id)"
}
# ring_of DB ASSETS OUT: the keyring DB names, from this publish's files or
# the release whose assets are ASSETS, held to DB's SHA-256; prints its
# file name, nothing when DB names none.
ring_of() {
    local k f h
    # A database that cannot be read stops the publish, never "no keyring".
    k=$(keyring_in "$1") || die "cannot read the keyring entry of $(basename -- "$1")"
    [[ -n $k ]] || return 0
    read -r f h <<<"$k"
    if [[ -f $repo/$f ]]; then
        cp -- "$repo/$f" "$3"
    else
        fetch_asset "$2" "$f" "$3" || die "$f, named by a $CHANNEL database, is not on its release"
    fi
    [[ $(sha256sum <"$3" | cut -d' ' -f1) == "$h" ]] || die "$f is not the file its database names (SHA-256)"
    printf '%s' "$f"
}
ring_ch=$CHANNEL
((NONFREE_CHANNEL == 0)) || ring_ch=${CHANNEL%"$NONFREE_SUFFIX"}
ring_assets=$assets
if [[ $ring_ch != "$CHANNEL" ]]; then
    ring_rel=$(release_json "$ring_ch")
    ring_assets='[]'
    [[ -z $ring_rel ]] || ring_assets=$(all_assets "$(jq -r .id <<<"$ring_rel")")
fi
if [[ -z $current_db ]] && fetch_asset "$ring_assets" "$MAIN_DB.db" "$work/current.db"; then
    fetch_asset "$ring_assets" "$MAIN_DB.db.sig" "$work/current.db.sig" ||
        die "the $ring_ch release has $MAIN_DB.db without its signature"
    sigerr=$(sig_verify "$work/current.db.sig" "$work/current.db" "$trusted") ||
        die "the published $ring_ch database does not match its signature ($sigerr)"
    current_db=$work/current.db
fi
now_ring=''
[[ -z $current_db ]] || now_ring=$(ring_of "$current_db" "$ring_assets" "$work/now-keyring.pkg")
# A -nonfree database names no keyring: its machines hold [simurvan]'s.
new_ring=''
if ((NONFREE_CHANNEL == 0)); then
    new_ring=$(ring_of "$repo/$REPO_NAME.db.tar.gz" "$assets" "$work/new-keyring.pkg")
    if [[ -z $new_ring && ${EXACT:-} == 1 ]]; then
        die "the $CHANNEL database would name no simurvan-keyring: a machine installed from it would never get a new key; nothing uploaded"
    fi
fi
signed=("$repo/$REPO_NAME.db.tar.gz.sig" "$repo/$REPO_NAME.db.tar.gz" "$repo/$REPO_NAME.files.tar.gz.sig" "$repo/$REPO_NAME.files.tar.gz")
for p in "$@"; do
    signed+=("$repo/$(basename -- "$p").sig" "$repo/$(basename -- "$p")")
done
if [[ -n $now_ring ]]; then
    "$HERE/keyring-accepts.sh" "$work/now-keyring.pkg" "${signed[@]}" ||
        die "machines that hold $now_ring, the keyring $ring_ch serves now, would refuse this publish (above): a key or signing subkey they do not hold yet signs only after a keyring with its public half is published and taken (docs/KEY-ROTATION.md); nothing uploaded"
fi
if [[ -n $new_ring ]]; then
    "$HERE/keyring-accepts.sh" "$work/new-keyring.pkg" "${signed[@]}" ||
        die "$new_ring, the keyring the new $CHANNEL database names, does not take what this publish signs (above): a machine installed from $CHANNEL, or that takes it, would refuse the channel; publish a keyring that trusts the signing key (for stable: a lock naming one, docs/KEY-ROTATION.md stage 2); nothing uploaded"
fi

# The database built on must still be the published one.
assets=$(all_assets)
if [[ ${EXACT:-} != 1 && $(asset_stamp "$REPO_NAME.db") != "$db_stamp" ]]; then
    die "the $CHANNEL database changed while this publish was building on it (was ${db_stamp:-none}, now $(asset_stamp "$REPO_NAME.db" | sed 's/^$/none/')); nothing uploaded: publish again"
fi
for p in "$@"; do
    b=$(basename -- "$p")
    upload "$repo/$b" "$b"
    upload "$repo/$b.sig" "$b.sig"
done
# Each database and its signature are both uploaded before either takes
# its place, so a client finds the new database next to the old signature
# only for the few API calls between their swaps.
for n in db files; do
    stage "$repo/$REPO_NAME.$n.tar.gz" "$REPO_NAME.$n"
    [[ $n != db ]] || our_db=$uploaded_id
    stage "$repo/$REPO_NAME.$n.tar.gz.sig" "$REPO_NAME.$n.sig"
    swap "$REPO_NAME.$n"
    swap "$REPO_NAME.$n.sig"
    say "uploaded $REPO_NAME.$n and $REPO_NAME.$n.sig"
done

# Remove package files the database no longer names, while the database is
# still the one just uploaded: a later publish's names files this one never
# saw. Files the previous database names are left for the next publish to
# remove: a client given that database by the public link, minutes stale,
# still finds them (audit RX-CI-7).
keep=$(tar -xzOf "$repo/$REPO_NAME.db.tar.gz" --wildcards '*/desc' | awk '/^%FILENAME%$/ { getline; print; print $0 ".sig" }')
assets=$(all_assets)
[[ $(asset_id "$REPO_NAME.db") == "$our_db" ]] ||
    die "another publish replaced the $CHANNEL database after this one; removing nothing (it names the files it needs)"
while IFS=$'\t' read -r id name; do
    [[ $name == "$REPO_NAME".db* || $name == "$REPO_NAME".files* ]] && continue
    grep -qxF -- "$name" <<<"$keep" && continue
    if grep -qxF -- "$name" <<<"$prev_keep"; then
        say "kept $name for now (the previous database names it)"
        continue
    fi
    gh_api DELETE "$API/releases/assets/$id" >/dev/null
    say "removed $name (no longer in the database)"
done < <(jq -r '.[] | [.id, .name] | @tsv' <<<"$assets")
say "$CHANNEL: $(tr '\n' ' ' <<<"$keep")"
