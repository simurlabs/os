#!/usr/bin/env bash
# One frozen copy of the simurvan channels for the ISO E2E install job:
# each channel's database with its signature, and the package files it
# names with theirs, downloaded once when the job starts and checked, so
# the installed system reads the same signed files for the whole run
# (tests/e2e/repo-frozen-lib.sh) instead of the live repository, which a
# publish changes under it (ISO E2E run 49078782434, attempt 1: Packages'
# "Publish to testing" ran at the same time, and the guest's pacman got a
# 404 for simurvan.db.sig, so Chromium, the real update and the kernel
# chain failed).
#
#   tests/e2e/freeze-repo.sh OUT_DIR [--without NAME]... [CHANNEL...]
#
# CHANNEL defaults to the channels a fresh install reads: REPO_CHANNEL of
# packaging/repo.conf, and its -nonfree channel when NONFREE_CHANNELS
# names it. OUT_DIR/<channel>/ gets <database>.db and .db.sig (the
# names pacman asks for), and every package file the database names with
# its .sig but those of a package named by --without; OUT_DIR is replaced
# only once every channel is whole.
#
# The checks are pacman's, made here before the guest makes them again
# with its own keyring (SigLevel = Required DatabaseRequired, never
# relaxed): every signature on the database and on each package is a good
# one by a key of REPO_TRUSTED_FPRS (by its primary fingerprint, so the
# signing subkey counts as its primary; any trusted key, so this holds
# through the key's stages, ADR 0145), with the public keys of
# packaging/simurvan-keyring/simurvan.asc; a signature by any other key,
# a revoked or expired one included, fails it, as pacman refuses a file
# with any signature by a key it does not trust. Each package's sha256 is
# the database's. A database and signature that do not verify together
# are what a publish leaves for a moment (the two are swapped one after
# the other, and the public link can serve the previous database for
# minutes), as is a package the database names that is gone: the whole
# channel is downloaded again, FREEZE_TRIES times in all (default 10),
# FREEZE_DELAY seconds apart (default 30), then it fails, saying the
# channel is being published or is broken. Nothing is ever taken
# unchecked.
#
# FREEZE_REPO_URL, FREEZE_KEYRING and FREEZE_TRUSTED_FPRS stand for
# REPO_URL, simurvan.asc and REPO_TRUSTED_FPRS (tests/repo_frozen_test.sh).
# Needs bash, curl, gpg, tar with gzip, sha256sum.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PKG=$HERE/../../packaging
# shellcheck source=../packaging/repo.conf
source "$PKG/repo.conf"
BASE=${FREEZE_REPO_URL:-$REPO_URL}
KEYRING=${FREEZE_KEYRING:-$PKG/simurvan-keyring/simurvan.asc}
TRUSTED=${FREEZE_TRUSTED_FPRS:-$REPO_TRUSTED_FPRS}
TRIES=${FREEZE_TRIES:-10}
DELAY=${FREEZE_DELAY:-30}

say() { printf '==> %s\n' "$*"; }
die() { printf 'freeze-repo: %s\n' "$*" >&2; exit 1; }
usage() { die "usage: tests/e2e/freeze-repo.sh OUT_DIR [--without NAME]... [CHANNEL...]"; }

OUT=${1:-}
[[ -n $OUT && $OUT != -* ]] || usage
shift
without=()
while (($#)) && [[ $1 == --* ]]; do
    case $1 in
        --without) [[ ${2:-} =~ ^[a-z0-9@._+-]+$ ]] || die "--without needs a package name"; without+=("$2"); shift 2 ;;
        *) usage ;;
    esac
done
channels=("$@")
if ((${#channels[@]} == 0)); then
    channels=("$REPO_CHANNEL")
    [[ " ${NONFREE_CHANNELS:-} " != *" $REPO_CHANNEL "* ]] || channels+=("$REPO_CHANNEL$NONFREE_SUFFIX")
fi
for c in "${channels[@]}"; do
    [[ $c =~ ^[a-z0-9_-]+$ ]] || die "bad channel: $c"
done
[[ $TRIES =~ ^[1-9][0-9]*$ && $DELAY =~ ^[0-9]+$ ]] || die "FREEZE_TRIES is a count from 1, FREEZE_DELAY seconds"
for f in $TRUSTED; do
    [[ $f =~ ^[0-9A-F]{40}$ ]] || die "not a primary fingerprint in the trusted keys: $f"
done
[[ -n ${TRUSTED// /} ]] || die "no trusted key (REPO_TRUSTED_FPRS)"
[[ -s $KEYRING ]] || die "no keyring at $KEYRING"

work=$(mktemp -d)
trap 'gpgconf --homedir "$work/gnupg" --kill all 2>/dev/null || true; rm -rf -- "$work"' EXIT
install -d -m700 "$work/gnupg"
gpg --homedir "$work/gnupg" --batch --quiet --import "$KEYRING" 2>/dev/null || die "cannot import $KEYRING"

# trusted SIG FILE: SIG holds at least one signature of FILE, and every
# one is good and by a trusted key (VALIDSIG's last field is the primary's
# fingerprint). Prints the signers.
trusted() {
    local status n good fprs f
    status=$(gpg --homedir "$work/gnupg" --batch --status-fd 1 --verify "$1" "$2" 2>/dev/null) || return 1
    n=$(grep -c '^\[GNUPG:\] NEWSIG' <<<"$status" || true)
    good=$(grep -c '^\[GNUPG:\] GOODSIG ' <<<"$status" || true)
    ((n >= 1 && good == n)) || return 1
    fprs=$(awk '$2 == "VALIDSIG" { print $NF }' <<<"$status")
    [[ $(grep -c . <<<"$fprs") == "$n" ]] || return 1
    for f in $fprs; do
        [[ " $TRUSTED " == *" $f "* ]] || return 1
    done
    printf '%s' "$(sort -u <<<"$fprs" | tr '\n' ' ' | sed 's/ $//')"
}

get() { # get URL FILE: curl's own retries for the network; a 404 fails at once
    curl -fsSL --retry 4 --retry-delay 5 --connect-timeout 20 --speed-time 60 --speed-limit 10000 -o "$2" "$1"
}

# entries DB: one line per package of the database, "FILENAME NAME
# SHA256SUM" from its desc (a field it lacks is left empty, so the line
# does not have three words).
entries() {
    local d
    tar -tzf "$1" | grep '/desc$' | while IFS= read -r d; do
        tar -xzOf "$1" "$d" | awk '
            /^%(FILENAME|NAME|SHA256SUM)%$/ { k = $0; getline; v[k] = $0 }
            END { print v["%FILENAME%"], v["%NAME%"], v["%SHA256SUM%"] }'
    done
}

REASON=''
# freeze CHANNEL DIR: one consistent copy of CHANNEL in DIR, or REASON set.
freeze() {
    local ch=$1 dir=$2 db signers list file name sum extra kept=0 total=0 left=()
    db=$REPO_NAME
    [[ $ch == *"$NONFREE_SUFFIX" ]] && db=$NONFREE_NAME
    rm -rf -- "$dir"
    mkdir -p -- "$dir"
    if ! get "$BASE/$ch/$db.db" "$dir/$db.db" || ! get "$BASE/$ch/$db.db.sig" "$dir/$db.db.sig"; then
        REASON="cannot download $db.db and $db.db.sig of $ch"
        return 1
    fi
    if ! signers=$(trusted "$dir/$db.db.sig" "$dir/$db.db"); then
        REASON="$ch: $db.db and $db.db.sig do not verify together by a trusted key"
        return 1
    fi
    if ! list=$(entries "$dir/$db.db") || [[ -z $list ]]; then
        REASON="$ch: $db.db is not a package database, or names no package"
        return 1
    fi
    while read -r file name sum extra; do
        # A name for a file in DIR, never a path (the database is signed,
        # but nothing it says is written outside DIR).
        [[ -z ${extra:-} && $file =~ ^[A-Za-z0-9_][A-Za-z0-9._+-]*\.pkg\.tar\.[a-z0-9]+$ && $name =~ ^[a-z0-9@._+-]+$ && ${sum:-} =~ ^[0-9a-f]{64}$ ]] ||
            { REASON="$ch: $db.db has an entry that is not a package's file, name and sha256: '$file $name ${sum:-}'"; return 1; }
        total=$((total + 1))
        if [[ " ${without[*]} " == *" $name "* ]]; then
            left+=("$name")
            continue
        fi
        if ! get "$BASE/$ch/$file" "$dir/$file" || ! get "$BASE/$ch/$file.sig" "$dir/$file.sig"; then
            REASON="$ch: $file or its .sig, named by the database, cannot be downloaded"
            return 1
        fi
        [[ $(sha256sum -- "$dir/$file" | cut -d' ' -f1) == "$sum" ]] ||
            { REASON="$ch: $file is not the file its database names (sha256)"; return 1; }
        trusted "$dir/$file.sig" "$dir/$file" >/dev/null ||
            { REASON="$ch: $file.sig is not a good signature of $file by a trusted key"; return 1; }
        kept=$((kept + 1))
    done <<<"$list"
    say "$ch: $db.db $(sha256sum -- "$dir/$db.db" | cut -d' ' -f1), signed by $signers; $kept of $total packages with their signatures${left[*]:+, left out: ${left[*]}}"
}

for ch in "${channels[@]}"; do
    ok=0
    for ((try = 1; try <= TRIES; try++)); do
        if freeze "$ch" "$work/new/$ch"; then
            ok=1
            break
        fi
        say "$ch, try $try of $TRIES: $REASON"
        ((try == TRIES)) || sleep "$DELAY"
    done
    ((ok)) || die "$ch: no consistent copy in $TRIES tries ($REASON): the channel is being published right now, or what it serves is broken; nothing was frozen"
done
mkdir -p -- "$(dirname -- "$OUT")"
rm -rf -- "$OUT"
mv -- "$work/new" "$OUT"
say "frozen in $OUT: ${channels[*]}"
