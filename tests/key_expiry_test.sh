#!/usr/bin/env bash
# simurvan:lane workflow
# The signing keys must stay valid: after the repository's signing key
# expires pacman refuses the simurvan repository and no system can update;
# after the release key's, no release can be signed. Fails when
# packaging/simurvan-keyring/simurvan.asc does not hold exactly the keys
# repo.conf trusts and revokes, or release.asc exactly the release key, or
# when a key that signs (REPO_KEY_FPR's signing subkey REPO_SUBKEY_FPR, the
# release key's RELEASE_SUBKEY_FPR, and while it is still trusted the old
# key REPO_OLD_KEY_FPR) expires within MIN_DAYS (default 90): time to
# renew it with its offline primary (docs/KEY-ROTATION.md). Needs gpg only.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
MIN_DAYS=${MIN_DAYS:-90}
K=$ROOT/packaging/simurvan-keyring
fails=0
fail() { echo "FAIL $*"; fails=$((fails + 1)); }

primaries() { gpg --batch --with-colons --show-keys "$1" 2>/dev/null | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }' | sort; }
# shellcheck disable=SC2086  # one word per fingerprint
want=$(printf '%s\n' $REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS | sort)
[[ $(primaries "$K/simurvan.asc") == "$want" ]] ||
    fail "simurvan.asc holds $(primaries "$K/simurvan.asc" | tr '\n' ' ')but repo.conf trusts and revokes $(tr '\n' ' ' <<<"$want")"
[[ $(primaries "$K/release.asc") == "$RELEASE_PRIMARY_FPR" ]] ||
    fail "release.asc holds $(primaries "$K/release.asc" | tr '\n' ' ')not the release key $RELEASE_PRIMARY_FPR alone"

# expiry FILE FPR: when the key (primary or subkey) FPR in FILE expires:
# seconds since 1970, empty for never, `none` when FILE has no such
# usable signing key.
expiry() {
    gpg --batch --with-colons --show-keys "$1" 2>/dev/null | awk -F: -v want="$2" '
        $1 == "pub" || $1 == "sub" { e = $7; use = ($2 !~ /[erdi]/ && $12 ~ /s/); next }
        $1 == "fpr" && $10 == want { found = 1; print (use ? e : "none"); exit }
        END { if (!found) print "none" }'
}
watch() { # watch WHAT FILE FPR
    local what=$1 exp days when
    exp=$(expiry "$2" "$3")
    if [[ $exp == none ]]; then
        fail "$what ($3) is not a usable signing key in ${2##*/}"
        return
    fi
    if [[ -z $exp ]]; then
        echo "ok: $what ($3) never expires"
        return
    fi
    days=$(((exp - $(date +%s)) / 86400))
    when=$(date -u -d "@$exp" +%Y-%m-%d)
    if ((days < MIN_DAYS)); then
        fail "$what ($3) expires on $when ($days days): renew it now (docs/KEY-ROTATION.md)"
    else
        echo "ok: $what ($3) expires on $when ($days days left)"
    fi
}
watch "the repository signing subkey" "$K/simurvan.asc" "$REPO_SUBKEY_FPR"
watch "the release signing subkey" "$K/release.asc" "$RELEASE_SUBKEY_FPR"
if [[ " $REPO_TRUSTED_FPRS " == *" $REPO_OLD_KEY_FPR "* ]]; then
    watch "the old repository key, still trusted" "$K/simurvan.asc" "$REPO_OLD_KEY_FPR"
fi
((fails == 0))
