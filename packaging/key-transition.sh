#!/usr/bin/env bash
# The one-time move to the new repository key (ADR 0145): the keyring
# that trusts both keys, signed by the OLD key, published into every
# channel of REPO_TRANSITION_CHANNELS with that channel's database signed
# by the old key too. A machine that trusts only the old key then takes
# the new one with its next update; nothing it has to accept carries a
# signature by a key it does not know (pacman refuses a database or
# package with any signature by an unknown key).
#
#   GH_TOKEN=... packaging/key-transition.sh PACKAGE
#
# Run by Key transition's sign job only (.github/workflows/key-
# transition.yml), after packaging/check-keyring-package.sh PACKAGE and
# packaging/import-signing-key.sh with KEY_NAME=PKG_SIGNING_KEY; it builds
# nothing. Refuses unless repo.conf says REPO_KEY_STAGE=transition.
#
# 1. The keyring that is published: candidates' copy when an earlier run
#    stored one (so every channel serves the same bytes), else PACKAGE,
#    signed here by REPO_OLD_KEY_FPR. Either is checked again
#    (check-keyring-package.sh) and its .sig must be one good signature by
#    the old key, neither expired nor revoked (packaging/signature.sh).
# 2. candidates (ADR 0013) stores it for good: what Promote's next cut
#    takes for stable, and what a machine that missed the transition
#    installs by hand (pacman -U, docs/KEY-ROTATION.md).
# 3. Each channel: stable gets exactly the files of packaging/channels/
#    stable.lock (from candidates, held to the lock) with its
#    simurvan-keyring swapped for this one (EXACT=1); any other channel
#    gets the keyring added to its published database. Signatures are
#    kept (KEEP_SIGS=1): nothing but the keyring and the databases is
#    signed, and only by the old key.
# 4. Each channel's database is read back: one signature, by the old key,
#    and the keyring in it.
# Running it again is safe: what is published already is kept.
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
die() { printf 'key-transition: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }
(($# == 1)) || die "usage: key-transition.sh PACKAGE"
[[ $REPO_KEY_STAGE == transition ]] ||
    die "packaging/repo.conf says REPO_KEY_STAGE=$REPO_KEY_STAGE: the transition is over, the old key signs nothing more (ADR 0145)"
[[ " $REPO_TRUSTED_FPRS " == *" $REPO_OLD_KEY_FPR "* && " $REPO_TRUSTED_FPRS " == *" $REPO_KEY_FPR "* ]] ||
    die "the transition keyring must trust both REPO_OLD_KEY_FPR and REPO_KEY_FPR (REPO_TRUSTED_FPRS=$REPO_TRUSTED_FPRS)"
[[ -n ${GH_TOKEN:-} ]] || die "GH_TOKEN is not set"
OLD=$REPO_OLD_KEY_FPR
gpg --batch --list-secret-keys "$OLD" >/dev/null 2>&1 ||
    die "the secret half of $OLD is not in the gpg keyring (import-signing-key.sh, KEY_NAME=PKG_SIGNING_KEY)"
REPO_URL=${PUBLISH_REPO_URL:-$REPO_URL}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
get() { curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o "$1" "$2"; }

# only_old SIG DATA: SIG is one good signature of DATA by a key neither
# expired nor revoked (packaging/signature.sh, audit RV-CI-6), whose
# primary is the old key.
only_old() {
    local status fpr
    status=$(gpg --batch --status-fd 1 --verify "$1" "$2" 2>/dev/null) || return 1
    fpr=$(sig_signer "$status") || return 1
    [[ $fpr == "$OLD" ]]
}

name=$(basename -- "$1")
pkg=$work/$name
if get "$pkg" "$REPO_URL/candidates/$name" && get "$pkg.sig" "$REPO_URL/candidates/$name.sig"; then
    say "$name is in candidates already (an earlier run): publishing that copy"
    "$HERE/check-keyring-package.sh" "$pkg"
else
    rm -f -- "$pkg" "$pkg.sig"
    cp -- "$1" "$pkg"
    "$HERE/check-keyring-package.sh" "$pkg"
    gpg --batch --yes --local-user "$OLD" --detach-sign --no-armor --output "$pkg.sig" "$pkg" ||
        die "cannot sign $name with $OLD"
fi
only_old "$pkg.sig" "$pkg" || die "$name.sig is not one signature by $OLD"

say "candidates: $name"
"$HERE/publish-github.sh" candidates "$pkg"

for ch in $REPO_TRANSITION_CHANNELS; do
    say "$ch: the transition keyring, the database signed by $OLD"
    if [[ $ch == stable ]]; then
        lock=$HERE/channels/stable.lock
        locked=$work/locked
        rm -rf -- "$locked" && mkdir -p -- "$locked"
        files=()
        for f in $("$HERE/channel-lock.sh" files "$lock"); do
            for s in "" .sig; do get "$locked/$f$s" "$REPO_URL/candidates/$f$s" || die "cannot fetch $f$s from candidates"; done
            [[ $f == simurvan-keyring-* ]] || files+=("$locked/$f")
        done
        "$HERE/channel-lock.sh" verify "$lock" "$locked"
        cp -- "$pkg" "$pkg.sig" "$locked/"
        EXACT=1 KEEP_SIGS=1 KEY_FPR=$OLD "$HERE/publish-github.sh" stable "${files[@]}" "$locked/$name"
    else
        KEEP_SIGS=1 KEY_FPR=$OLD "$HERE/publish-github.sh" "$ch" "$pkg"
    fi
done

# The public download link can serve the previous database for minutes
# after a publish: read each back until it is the new one, for a while.
for ch in $REPO_TRANSITION_CHANNELS; do
    ok=0
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if get "$work/$ch.db" "$REPO_URL/$ch/$REPO_NAME.db" && get "$work/$ch.db.sig" "$REPO_URL/$ch/$REPO_NAME.db.sig" &&
            only_old "$work/$ch.db.sig" "$work/$ch.db" &&
            tar -xzOf "$work/$ch.db" --wildcards '*/desc' | grep -qxF -- "$name"; then
            ok=1
            break
        fi
        sleep "${READBACK_WAIT:-30}"
    done
    ((ok)) || die "$ch: its database is not signed by $OLD alone with $name in it"
    say "$ch: serves $name, its database signed by $OLD alone"
done
say "the transition keyring is out in: $REPO_TRANSITION_CHANNELS. Next: docs/KEY-ROTATION.md, 'After the transition'"
