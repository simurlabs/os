#!/usr/bin/env bash
# Import a signing key from $KEY (an Actions secret of the environment the
# job runs in, ADR 0144) into gpg, and check it is the key packaging/
# repo.conf names for that secret. Used by the jobs of Packages, Packages
# (aarch64), aarch64 publish, Promote, ISO and Key transition that sign,
# and only by those: none of them builds anything (audit SH-3), except
# ISO's release build, which signs the medium manifest inside mkarchiso's
# run (ADR 0144 decision 4).
#
#   KEY=... [KEY_NAME=REPO_SIGNING_SUBKEY] [KEY_FPR=... [KEY_SUBKEY_FPR=...]] \
#       [EXPORT_TO=FILE] packaging/import-signing-key.sh
#
# KEY is what `gpg --armor --export-secret-subkeys FPR` prints: the
# primary key's secret stubbed (gpg lists it as `sec#`), the signing
# subkey's secret whole. That is enough to sign (gpg, given the primary's
# fingerprint, signs with the signing subkey, and every verifier here takes
# VALIDSIG's primary fingerprint) and cannot certify, so a stolen copy
# cannot make new subkeys or extend the key. A whole secret key (`gpg
# --export-secret-keys`) still imports, with a warning, except for
# PKG_SIGNING_KEY, the old repository key, which is a primary alone.
#
# KEY_NAME names the secret, and so the key it must be (ADR 0145):
#   REPO_SIGNING_SUBKEY     REPO_KEY_FPR, its signing subkey REPO_SUBKEY_FPR;
#                           refused unless REPO_KEY_STAGE is `new`
#   RELEASE_SIGNING_SUBKEY  RELEASE_PRIMARY_FPR, subkey RELEASE_SUBKEY_FPR
#   PKG_SIGNING_KEY         REPO_OLD_KEY_FPR, a primary that signs; only
#                           while REPO_KEY_STAGE is `transition` (Key
#                           transition's sign job)
# KEY_FPR (with KEY_SUBKEY_FPR, optional) names another key instead, and
# then no stage applies (tests). When a subkey is named, the usable secret
# signing key must be that subkey. EXPORT_TO writes the least that signs,
# for a program that keeps its own keyring (iso/build.sh's medium key):
# the secret subkeys only when there is a secret signing subkey, else the
# key; the key then stays out of GNUPGHOME (a throwaway keyring is used).
#
# The public keys of packaging/simurvan-keyring/simurvan.asc (every key
# the repository trusts) are imported too, so a publish can check the
# database and packages already published, which an earlier key signed.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
NAME=${KEY_NAME:-REPO_SIGNING_SUBKEY}
err() { printf '::error::%s\n' "$*"; exit 1; }
if [[ -n ${KEY_FPR:-} ]]; then
    FPR=$KEY_FPR SUBFPR=${KEY_SUBKEY_FPR:-} WARN_WHOLE=1
else
    case $NAME in
        REPO_SIGNING_SUBKEY)
            [[ ${REPO_KEY_STAGE:-} == new ]] ||
                err "REPO_SIGNING_SUBKEY may not sign yet: packaging/repo.conf says REPO_KEY_STAGE=${REPO_KEY_STAGE:-}, and machines trust only the old key until the transition keyring is out (ADR 0145, docs/KEY-ROTATION.md); nothing is signed with $REPO_KEY_FPR before REPO_KEY_STAGE=new"
            FPR=$REPO_KEY_FPR SUBFPR=$REPO_SUBKEY_FPR WARN_WHOLE=1 ;;
        RELEASE_SIGNING_SUBKEY)
            FPR=$RELEASE_PRIMARY_FPR SUBFPR=$RELEASE_SUBKEY_FPR WARN_WHOLE=1 ;;
        PKG_SIGNING_KEY)
            [[ ${REPO_KEY_STAGE:-} == transition ]] ||
                err "PKG_SIGNING_KEY signs only the transition keyring, while packaging/repo.conf says REPO_KEY_STAGE=transition (it says ${REPO_KEY_STAGE:-nothing}; ADR 0145)"
            FPR=$REPO_OLD_KEY_FPR SUBFPR=$REPO_OLD_KEY_FPR WARN_WHOLE=0 ;;
        *) err "$NAME: no key in packaging/repo.conf is named for it (REPO_SIGNING_SUBKEY, RELEASE_SIGNING_SUBKEY, PKG_SIGNING_KEY), and no KEY_FPR is given" ;;
    esac
fi
[[ $FPR =~ ^[0-9A-F]{40}$ ]] || err "the key's fingerprint ($FPR) is not a fingerprint"
[[ -z $SUBFPR || $SUBFPR =~ ^[0-9A-F]{40}$ ]] || err "the signing subkey's fingerprint ($SUBFPR) is not a fingerprint"
[[ -n ${KEY:-} ]] ||
    err "the $NAME secret is missing: it is a secret of this job's environment (ADR 0144), the output of gpg --armor --export-secret-subkeys $FPR"
# Copied on a phone, the armor lines (BEGIN/END) are easily left out: put
# them back around the body. The fingerprint check below still decides
# whether this is the right key.
k=$(printf '%s\n' "$KEY" | tr -d '\r')
case $k in
    *"BEGIN PGP PRIVATE KEY BLOCK"*) ;;
    *) k=$(printf -- '-----BEGIN PGP PRIVATE KEY BLOCK-----\n\n%s\n-----END PGP PRIVATE KEY BLOCK-----\n' "$k") ;;
esac
# With EXPORT_TO the key is wanted only in that file: it is imported into
# a keyring of its own, removed on exit, so the job's own keyring (read by
# everything the job runs later) never holds it (audit RX-CI-11).
if [[ -n ${EXPORT_TO:-} ]]; then
    GNUPGHOME=$(mktemp -d)
    export GNUPGHOME
    trap 'gpgconf --kill gpg-agent 2>/dev/null || :; rm -rf -- "$GNUPGHOME"' EXIT
fi
printf '%s\n' "$k" | gpg --batch --import ||
    err "$NAME is not an OpenPGP private key: paste the whole output of gpg --armor --export-secret-subkeys $FPR"
# The primary key the secret belongs to is the one named, not a key that
# merely has a subkey of that fingerprint.
cols=$(gpg --batch --with-colons --list-secret-keys "$FPR" 2>/dev/null) ||
    err "$NAME holds no secret of the key $FPR named in packaging/repo.conf (another key, or its signing subkey's secret left out)"
primary=$(awk -F: '$1 == "sec" { s = 1; next } s && $1 == "fpr" { print $10; exit }' <<<"$cols")
[[ $primary == "$FPR" ]] || err "$NAME is not the key $FPR named in packaging/repo.conf (its primary key is ${primary:-none})"
# Something in it signs: a secret signing subkey, or a whole primary that
# signs. Field 15 is `#` for a stub, field 12 holds `s` for a key that
# signs, field 2 `e`, `r`, `d`, `i` for one that cannot be used.
signers=$(awk -F: '($1 == "sec" || $1 == "ssb") && $15 !~ /^#/ && $12 ~ /s/ && $2 !~ /[erdi]/ { print $1 }' <<<"$cols")
[[ -n $signers ]] || err "$NAME holds no usable secret signing key of $FPR (expired, revoked, or the signing subkey's secret is missing)"
# The same, with each one's own fingerprint (the fpr line after it).
signer_fprs=$(awk -F: '($1 == "sec" || $1 == "ssb") { u = ($15 !~ /^#/ && $12 ~ /s/ && $2 !~ /[erdi]/); next }
    $1 == "fpr" && u { print $10; u = 0 }' <<<"$cols")
if [[ -n $SUBFPR ]]; then
    # The signing key repo.conf names, and no other: gpg signs with the
    # newest usable one, which must be the one verifiers are told about.
    # (PKG_SIGNING_KEY's is its primary.)
    [[ $signer_fprs == "$SUBFPR" ]] ||
        err "$NAME signs with $(tr '\n' ' ' <<<"$signer_fprs" | sed 's/ $//'), not the signing key $SUBFPR named in packaging/repo.conf (renewed or replaced? docs/KEY-ROTATION.md)"
fi
if ((WARN_WHOLE)) && awk -F: '$1 == "sec" && $15 !~ /^#/ { found = 1 } END { exit !found }' <<<"$cols"; then
    printf "::warning::%s holds the primary key's secret, which only certifies: store gpg --armor --export-secret-subkeys %s instead (ADR 0144)\n" "$NAME" "$FPR"
fi
if [[ -n ${EXPORT_TO:-} ]]; then
    (
        umask 077
        if grep -qx ssb <<<"$signers"; then
            gpg --batch --armor --export-secret-subkeys "$FPR" >"$EXPORT_TO"
        else
            gpg --batch --armor --export-secret-keys "$FPR" >"$EXPORT_TO"
        fi
    ) || err "cannot export the signing key to $EXPORT_TO"
fi
# Every key the repository trusts, public halves only, to check what is
# already published (signed by an earlier key) against.
TRUST=$HERE/simurvan-keyring/simurvan.asc
if [[ -f $TRUST ]]; then
    gpg --batch --quiet --import "$TRUST" 2>/dev/null || err "cannot import the repository's public keys ($TRUST)"
fi
printf 'import-signing-key: %s is %s (%s)\n' "$NAME" "$FPR" "$(tr '\n' ' ' <<<"$signers" | sed 's/ $//')"
