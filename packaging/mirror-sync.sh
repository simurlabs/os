#!/usr/bin/env bash
# Copy simurvan channels from the GitHub releases (REPO_URL) to the Forgejo
# mirror (MIRROR_API, MIRROR_REPO in packaging/repo.conf): ADR 0020.
#
#   MIRROR_TOKEN=... packaging/mirror-sync.sh CHANNEL...
#
# Byte-for-byte: nothing is signed or rebuilt. For each channel the GitHub
# database is verified against the repository key, package files the mirror
# lacks are downloaded, checked against the database's SHA-256 and uploaded
# with their .sig, then the databases (each with its signature: both staged,
# then both swapped), then files the database no longer names are deleted
# (the order publish-github.sh uses, so the mirror's database never names a
# missing file), and last the mirror's database must be the same bytes as
# GitHub's. GitHub is only read.
#
# A package file the mirror refuses (413: Codeberg's limit for one file,
# or the owner's storage quota) is left out with its signature, and the
# run goes on and ends with a ::warning:: naming it (ADR 0391): clients
# read REPO_URL first and the mirror only after it, so such a file comes
# from GitHub. When the mirror refuses a database or its signature it is
# out of room: nothing is swapped or deleted, so it keeps serving its
# previous copy whole (that database and every file it names), the run
# says so as a ::warning:: and goes on to the next channel (ADR 0392);
# the owner raising the quota lets the next run bring it in step.
#
# Only free software is copied (ADR 0043: Codeberg's terms, section 2(1)):
# a -nonfree channel ([simurvan-nonfree], GitHub only) is refused before
# anything is read, and a channel whose signed database names a package of
# NONFREE_PACKAGES, or one with a LicenseRef-* license, is refused before
# anything is uploaded.
#
# SYNC_API, SYNC_REPO, MIRROR_SOURCE_URL, MIRROR_DOWNLOAD_URL and
# MIRROR_KEYFILE point it at stand-ins (tests/mirror_sync_test.sh).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
die() { printf 'mirror-sync: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

(($#)) || die "usage: mirror-sync.sh CHANNEL..."
for c in "$@"; do
    [[ $c != *"${NONFREE_SUFFIX:--nonfree}"* && $c != *nonfree* ]] ||
        die "$c: [${NONFREE_NAME:-simurvan-nonfree}] is never copied to a mirror: it is not free software, and GitHub is its only host (ADR 0043)"
done
[[ -n ${MIRROR_TOKEN:-} ]] || die "MIRROR_TOKEN is not set"
for t in curl jq gpg sha256sum tar; do command -v "$t" >/dev/null || die "$t is missing"; done
SRC=${MIRROR_SOURCE_URL:-$REPO_URL}
DL=${MIRROR_DOWNLOAD_URL:-${CHANNEL_MIRRORS%% *}}
API=${SYNC_API:-${MIRROR_API:?}}/repos/${SYNC_REPO:-${MIRROR_REPO:?}}
KEYFILE=${MIRROR_KEYFILE:-$HERE/simurvan-keyring/simurvan.asc}
[[ -n $DL ]] || die "CHANNEL_MIRRORS is empty in repo.conf"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GNUPGHOME=$work/gnupg
mkdir -m700 -- "$GNUPGHOME"
gpg --batch --quiet --import "$KEYFILE" 2>/dev/null || die "cannot import $KEYFILE"

fj() { # fj METHOD URL [curl args...]
    local m=$1 u=$2
    shift 2
    curl -fsS --retry 3 -X "$m" -H "Authorization: token $MIRROR_TOKEN" -H "Accept: application/json" "$@" "$u"
}
get() { curl -fsSL --retry 3 --retry-all-errors -o "$2" "$1"; }
# same A B: the two files hold the same bytes. sha256sum (coreutils), not
# cmp (diffutils): archlinux:latest has no cmp, and Promote's mirror job
# failed every day from 2026-11-30 to 2026-12-04 on "cmp: command not
# found" (run 47266827471), the way pacman-repo.sh once did.
same() { [[ $(sha256sum <"$1" | cut -d' ' -f1) == "$(sha256sum <"$2" | cut -d' ' -f1)" ]]; }

repo=$(fj GET "$API") || die "cannot read the mirror repository $API"
# Releases are a unit of the repository that can be switched off.
[[ $(jq -r .has_releases <<<"$repo") == true ]] ||
    die "releases are off in the mirror repository: Settings > Units > Overview > Enable repository releases"
# A Forgejo release needs a tag, and a tag needs a commit: an empty
# repository gets one README first.
if [[ $(jq -r .empty <<<"$repo") == true ]]; then
    say "the mirror repository is empty: adding a README"
    readme="Signed pacman repository for Simurvan: a copy of the simurvan channels of
github.com/simurlabs/pkgs, made by CI (packaging/mirror-sync.sh in
github.com/simurlabs/os). Do not edit by hand."
    fj POST "$API/contents/README.md" -H "Content-Type: application/json" \
        -d "$(jq -n --arg c "$(printf '%s\n' "$readme" | base64 -w0)" '{content: $c, message: "README"}')" >/dev/null
fi

# GitHub's download links can serve the previous database for a few
# minutes after a publish, naming files the publish already deleted. Such a
# miss is "stale" (exit 3): the channel is copied again from a fresh
# download, up to MIRROR_TRIES times, MIRROR_WAIT seconds apart. Nothing on
# the mirror has moved yet at that point (packages come before databases,
# and only files the database names are uploaded).
stale() {
    printf 'mirror-sync: %s: %s: missing or not matching (a file cached from before the last publish?)\n' "$ch" "$1" >&2
    exit 3
}
sync_channel() {
    local ch=$1 d=$work/$1
    local rel rid n s want name id b sum size f
    rm -rf -- "$d"
    [[ $ch =~ ^(testing|rc|stable)(-aarch64)?$ ]] || die "not a channel the mirror carries: $ch"
    mkdir -p -- "$d"
    for n in db files; do
        for s in "" .sig; do
            # publish-github.sh replaces an asset by deleting it and then
            # renaming the new one, already uploaded, to its name (it used
            # to upload only after the delete), so right after a publish
            # the database or its signature can be missing for a moment
            # (404). Stale, so tried again: Packages run 47258780252 got 404 on
            # simurvan.files and Packages (aarch64) run 47258780361 on
            # simurvan.db, both seconds after their own publish (2026-12-04).
            get "$SRC/$ch/$REPO_NAME.$n$s" "$d/$REPO_NAME.$n$s" ||
                stale "$REPO_NAME.$n$s (not served: replaced by a publish still under way?)"
        done
        # A mismatch is most often one of the pair cached from before the
        # last publish (seen 2026-11-30, Packages (aarch64) run 46315236235): stale, so tried
        # again; a real forgery fails every try and is never copied.
        # packaging/signature.sh's rule, by a key of REPO_TRUSTED_FPRS
        # (SIG_TRUSTED_FPRS in tests): gpg exits 0 for an expired or
        # revoked key's signature.
        sigerr=$(sig_verify "$d/$REPO_NAME.$n.sig" "$d/$REPO_NAME.$n") ||
            stale "$REPO_NAME.$n (does not match its signature: $sigerr)"
    done
    # FILENAME, SHA256SUM and CSIZE of every package, as the signed
    # database has them (one desc file per package).
    : >"$d/pkgs.tsv"
    while IFS= read -r -d '' f; do
        awk '/^%FILENAME%$/ { getline; f = $0 } /^%SHA256SUM%$/ { getline; h = $0 }
             /^%CSIZE%$/ { getline; z = $0 } END { print f "\t" h "\t" z }' "$f" >>"$d/pkgs.tsv"
    done < <(mkdir -p "$d/db" && tar -xzf "$d/$REPO_NAME.db" -C "$d/db" && find "$d/db" -name desc -print0 | sort -z)
    awk -F'\t' 'NF != 3 || $1 == "" || $2 !~ /^[0-9a-f]{64}$/ || $3 !~ /^[0-9]+$/ { exit 1 }' "$d/pkgs.tsv" ||
        die "$ch: a package in the database lacks its file name, SHA-256 or size"
    # A name an attachment cannot have as it is (audit SH-19): an epoch's
    # ":" or a "+" in a version is changed on the way (a "+" in the
    # upload's query is a space), and pacman would get a 404. Refused
    # before anything is uploaded; publish-github.sh refuses them too.
    local odd
    odd=$(cut -f1 "$d/pkgs.tsv" | grep -Ev '^[A-Za-z0-9_-][A-Za-z0-9._-]*$' | tr '\n' ' ' || true)
    [[ -z $odd ]] || die "$ch: ${odd% }: a release asset named with characters outside A-Z a-z 0-9 . _ - (an epoch's ':', a '+') is not served under that name (GitHub renames it; a '+' in the upload's query is a space), so pacman would get a 404; refusing the channel"
    # Free software only (ADR 0043): nothing is uploaded for a channel that
    # names a package of [simurvan-nonfree], however it got there.
    local bad
    bad=$(find "$d/db" -name desc -exec awk -v nf=" ${NONFREE_PACKAGES:-} " '
        /^%NAME%$/ { getline; n = $0; if (index(nf, " " n " ")) print n " (one of NONFREE_PACKAGES)" }
        /^%LICENSE%$/ { while ((getline l) > 0 && l != "") if (l ~ /^LicenseRef-/) print n " (license " l ")" }
    ' {} + | sort -u | tr '\n' ' ')
    [[ -z $bad ]] || die "$ch: refusing to copy a channel with software that is not free: $bad(ADR 0043)"

    rel=$(fj GET "$API/releases/tags/$ch" 2>/dev/null || true)
    if [[ -z $rel ]]; then
        say "$ch: creating the release"
        rel=$(fj POST "$API/releases" -H "Content-Type: application/json" -d "$(jq -n --arg t "$ch" \
            '{tag_name: $t, name: ("simurvan " + $t), body: "pacman repository channel, copied from github.com/simurlabs/pkgs by CI. Do not edit by hand."}')")
    fi
    rid=$(jq -r .id <<<"$rel")
    [[ $rid =~ ^[0-9]+$ ]] || die "$ch: no release id"
    assets() { fj GET "$API/releases/$rid" | jq -r '.assets[] | [.id, .name, .size] | @tsv'; }
    ids() { assets | awk -F'\t' -v n="$1" '$2 == n { print $1 }'; }
    # up FILE NAME: FILE in NAME's place. One that replaces a file goes up
    # under a staging name first and is renamed to NAME (PATCH
    # .../releases/ID/assets/ATTACHMENT_ID) once the old one is deleted:
    # an upload that fails leaves the mirror serving what it had, never
    # nothing (audit SH-8). A staged file an earlier run left is deleted.
    # stage FILE NAME: a NAME the mirror lacks goes up under its name;
    # one it has goes up as staged.NAME, and its attachment id is kept in
    # STAGED for swap. swap NAME: the old NAME is deleted and staged.NAME
    # renamed to NAME. up FILE NAME: both, for a file that moves alone.
    declare -A STAGED=()
    # post NAME FILE: FILE uploaded as NAME, its attachment's JSON printed;
    # exit 4 when the mirror refuses it as too large (413), 1 on any other
    # failure.
    post() {
        local code
        code=$(curl -sS --retry 3 -o "$d/post.json" -w '%{http_code}' -X POST \
            -H "Authorization: token $MIRROR_TOKEN" -H "Accept: application/json" \
            -F "attachment=@$2" "$API/releases/$rid/assets?name=$1") || return 1
        [[ $code != 413 ]] || return 4
        [[ $code == 2[0-9][0-9] ]] || return 1
        cat -- "$d/post.json"
    }
    # stage FILE NAME (see above). When the mirror refuses FILE as too
    # large, the mirror is unchanged and $d/refused names it: it returns
    # 0 either way, so errexit holds inside it (a function called as a
    # condition runs without errexit).
    stage() {
        local i new rc=0
        rm -f -- "$d/refused"
        if [[ -z $(ids "$2") ]]; then
            post "$2" "$1" >/dev/null || rc=$?
            if ((rc == 4)); then printf '%s\n' "$2" >"$d/refused"; return 0; fi
            ((rc == 0)) || die "$ch: upload of $2 failed"
            say "$ch: uploaded $2"
            return
        fi
        while read -r i; do fj DELETE "$API/releases/$rid/assets/$i" >/dev/null; done < <(ids "staged.$2")
        new=$(post "staged.$2" "$1") || rc=$?
        if ((rc == 4)); then printf '%s\n' "$2" >"$d/refused"; return 0; fi
        ((rc == 0)) || die "$ch: upload of $2 failed (the mirror keeps the one it had)"
        new=$(jq -r .id <<<"$new")
        [[ $new =~ ^[0-9]+$ ]] || die "$ch: no attachment id for the upload of $2"
        STAGED[$2]=$new
    }
    swap() {
        local i old new=${STAGED[$1]:-}
        [[ -n $new ]] || return 0
        old=$(ids "$1")
        while read -r i; do fj DELETE "$API/releases/$rid/assets/$i" >/dev/null; done <<<"$old"
        fj PATCH "$API/releases/$rid/assets/$new" -H "Content-Type: application/json" \
            -d "$(jq -n --arg n "$1" '{name: $n}')" >/dev/null ||
            die "$ch: $1 is uploaded as staged.$1 (attachment $new) but could not be renamed: rename it to $1 on the mirror's $ch release"
        unset 'STAGED[$1]'
        say "$ch: uploaded $1"
    }
    refused() { [[ -f $d/refused ]]; }
    up() {
        stage "$1" "$2"
        refused || swap "$2"
    }
    # drop NAME...: every attachment under these names goes.
    drop() {
        local n i
        for n in "$@"; do
            while read -r i; do
                [[ -n $i ]] && fj DELETE "$API/releases/$rid/assets/$i" >/dev/null
            done < <(ids "$n")
        done
    }
    # A database or signature the mirror refuses: it is out of room. What
    # this run staged and the packages it added go again (they hold room
    # and the database the mirror keeps does not name them), and the
    # channel stops here, before any database is swapped or anything the
    # old database names is deleted, so the mirror's previous copy stays
    # whole.
    must() {
        local n
        stage "$1" "$2"
        refused || return 0
        for n in "${!STAGED[@]}"; do drop "staged.$n"; done
        ((${#added[@]} == 0)) || drop "${added[@]}"
        printf '::warning::%s: the mirror is out of room (413 on %s): it keeps serving its previous copy of %s whole, behind %s; more room (the owner'"'"'s quota) brings it in step on the next run\n' \
            "$ch" "$2" "$ch" "$SRC"
        exit 5
    }

    # Packages first. A file of the same name and size is the same file
    # (package names carry their version and are never rebuilt in place).
    local have
    local -a big=() added=()
    have=$(assets)
    asize() { awk -F'\t' -v n="$1" '$2 == n { print $3; exit }' <<<"$have"; }
    while IFS=$'\t' read -r b sum size; do
        get "$SRC/$ch/$b.sig" "$d/$b.sig" || stale "$b.sig (named by the database)"
        [[ $(asize "$b") == "$size" && $(asize "$b.sig") == "$(stat -c %s "$d/$b.sig")" ]] && continue
        get "$SRC/$ch/$b" "$d/$b" || stale "$b (named by the database)"
        [[ $(sha256sum "$d/$b" | cut -d' ' -f1) == "$sum" ]] || die "$ch: $b does not match the database's SHA-256"
        # Its signature goes up only beside it, never alone. A pair the
        # mirror did not hold before is remembered: it goes again if the
        # mirror runs out of room for the database (must).
        local fresh=no
        [[ -n $(asize "$b") || -n $(asize "$b.sig") ]] || fresh=yes
        up "$d/$b" "$b"
        if refused; then
            # A pair the mirror already holds is not these bytes (or the
            # size check would have skipped it): it goes, so a client gets
            # a 404 there and reads the file from REPO_URL, never bytes
            # that do not match the database.
            drop "$b" "$b.sig"
            big+=("$b ($size bytes)")
            say "$ch: the mirror refuses $b (413): left out, clients take it from $SRC"
        else
            up "$d/$b.sig" "$b.sig"
            if refused; then
                # Never a file without its signature: the file goes too.
                drop "$b" "$b.sig"
                big+=("$b ($size bytes)")
                say "$ch: the mirror refuses $b.sig (413): $b left out, clients take it from $SRC"
            elif [[ $fresh == yes ]]; then
                added+=("$b" "$b.sig")
            fi
        fi
        rm -f -- "$d/$b"
    done <"$d/pkgs.tsv"
    # Then the databases, unless the mirror already has these bytes. All
    # four (both databases and their signatures) are staged before any
    # replaces the old one (as publish-github.sh does), so a failed or
    # refused upload never leaves a new database beside an old signature
    # (audit RX-CI-8), nor this publish's simurvan.db beside the last
    # one's simurvan.files (ADR 0392).
    for f in db db.sig files files.sig; do
        if get "$DL/$ch/$REPO_NAME.$f" "$d/mirror.$f" 2>/dev/null && same "$d/mirror.$f" "$d/$REPO_NAME.$f"; then continue; fi
        # One the mirror never had goes up under its own name (stage):
        # on a channel's first copy, out of room for a later one, it goes
        # again with the packages, leaving no database at all rather than
        # one whose packages are gone (a client then reads REPO_URL).
        [[ -n $(ids "$REPO_NAME.$f") ]] || added+=("$REPO_NAME.$f")
        must "$d/$REPO_NAME.$f" "$REPO_NAME.$f"
    done
    for f in db db.sig files files.sig; do swap "$REPO_NAME.$f"; done
    # Then whatever the database no longer names.
    want=$(cut -f1 "$d/pkgs.tsv" | awk '{ print; print $0 ".sig" }'; printf '%s\n' "$REPO_NAME".{db,db.sig,files,files.sig})
    while IFS=$'\t' read -r id name _; do
        grep -qxF -- "$name" <<<"$want" && continue
        fj DELETE "$API/releases/$rid/assets/$id" >/dev/null
        say "$ch: removed $name (no longer in the database)"
    done < <(assets)
    # Last: what a client reads from the mirror is what GitHub serves.
    get "$DL/$ch/$REPO_NAME.db" "$d/check.db" || die "$ch: the mirror does not serve $REPO_NAME.db"
    same "$d/check.db" "$d/$REPO_NAME.db" || die "$ch: the mirror's database differs from GitHub's"
    if ((${#big[@]})); then
        printf '::warning::%s: the mirror refused %d package file(s) (413), served from %s only: %s\n' \
            "$ch" "${#big[@]}" "$SRC" "$(IFS=,; printf '%s' "${big[*]}")"
        say "$ch: mirror in step but for ${#big[@]} file(s) too large for it ($(wc -l <"$d/pkgs.tsv") packages)"
    else
        say "$ch: mirror in step ($(wc -l <"$d/pkgs.tsv") packages)"
    fi
}

TRIES=${MIRROR_TRIES:-10}
WAIT=${MIRROR_WAIT:-30}
for c in "$@"; do
    for ((try = 1; ; try++)); do
        # In the background so errexit holds inside it (it would not in an
        # if or ||); its exit status comes back through wait.
        sync_channel "$c" &
        if wait $!; then break; else rc=$?; fi
        # Out of room (ADR 0392): warned, its previous copy whole; on to
        # the next channel.
        ((rc != 5)) || break
        ((rc == 3 && try < TRIES)) || die "$c: not copied$( ((rc == 3)) && printf ' (still stale after %d tries)' "$TRIES")"
        say "$c: trying again in ${WAIT}s ($try of $TRIES)"
        sleep "$WAIT"
    done
done
