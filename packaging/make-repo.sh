#!/usr/bin/env bash
# Sign packages and add them to a signed pacman repository database.
#
#   KEY_FPR=<fingerprint> packaging/make-repo.sh REPO_DIR PACKAGE...
#
# REPO_DIR may already hold the database (it is updated, older versions of
# the same packages are dropped from it). Every package gets a detached
# signature (.sig) and the database and files lists are signed too, so a
# client with `SigLevel = Required` rejects anything changed on the way.
# The secret key must be in the gpg keyring already. KEEP_SIGS=1 keeps a
# PACKAGE.sig found next to a package instead of signing it again (it is
# still verified). Every signature is held to packaging/signature.sh's
# rule (gpg exits 0 for a key that has expired or is revoked): one good
# signature by the key KEY_FPR names or a key of REPO_TRUSTED_FPRS
# (SIG_TRUSTED_FPRS in tests). DB_NAME names the database instead of REPO_NAME (the
# aarch64 base repositories, ADR 0016).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
# shellcheck source=pkginfo.sh
source "$HERE/pkginfo.sh"
REPO_NAME=${DB_NAME:-$REPO_NAME}
die() { printf 'make-repo: %s\n' "$*" >&2; exit 1; }

REPO=${1:?REPO_DIR}
shift
(($#)) || die "no packages given"
[[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
gpg --batch --list-secret-keys "$KEY_FPR" >/dev/null 2>&1 || die "no secret key $KEY_FPR in the keyring"
key_primary=$(gpg --batch --with-colons --list-keys "$KEY_FPR" 2>/dev/null | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; exit }')
trusted="${SIG_TRUSTED_FPRS:-$REPO_TRUSTED_FPRS} $key_primary"
mkdir -p -- "$REPO"

added=()
for p in "$@"; do
    [[ -f $p && $p == *.pkg.tar.* && $p != *.sig ]] || die "not a package: $p"
    cp -- "$p" "$REPO/"
    f="$REPO/$(basename -- "$p")"
    # Check the copy repo-add will parse, including for callers that do not
    # use the publisher's package admission check.
    read_pkginfo "$f" >/dev/null
    rm -f -- "$f.sig"
    if [[ ${KEEP_SIGS:-} == 1 && -f $p.sig ]]; then
        # Promotion (ADR 0013): the signature testing served goes along
        # unchanged, so stable serves the same bytes.
        cp -- "$p.sig" "$f.sig"
    else
        gpg --batch --yes --local-user "$KEY_FPR" --detach-sign --no-armor --output "$f.sig" "$f"
    fi
    sigerr=$(sig_verify "$f.sig" "$f" "$trusted") || die "signature check failed for $f: $sigerr"
    added+=("$f")
done
db="$REPO/$REPO_NAME.db.tar.gz"
env -u GH_TOKEN GPGKEY="$KEY_FPR" repo-add --sign --key "$KEY_FPR" --verify --remove "$db" "${added[@]}"
for n in db files; do
    [[ -f $REPO/$REPO_NAME.$n.tar.gz.sig ]] || die "$REPO_NAME.$n is not signed"
done
ls -1 "$REPO"
