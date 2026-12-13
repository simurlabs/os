#!/usr/bin/env bash
# Import a signing key from $KEY (an Actions secret of the environment the
# job runs in, ADR 0144) into gpg, and check it is the key packaging/
# repo.conf names. Used by the jobs of Packages, Packages (aarch64),
# aarch64 publish, Promote and ISO that sign, and only by those: none of
# them builds anything (audit SH-3), except ISO's release build, which
# signs the medium manifest inside mkarchiso's run (ADR 0144 decision 4).
#
#   KEY=... [KEY_NAME=REPO_SIGNING_SUBKEY] [KEY_FPR=...] [EXPORT_TO=FILE] \
#       packaging/import-signing-key.sh
#
# KEY is what `gpg --armor --export-secret-subkeys FPR` prints: the
# primary key's secret stubbed (gpg lists it as `sec#`), the signing
# subkey's secret whole. That is enough to sign (gpg, given the primary's
# fingerprint, signs with the signing subkey, and every verifier here takes
# VALIDSIG's primary fingerprint) and cannot certify, so a stolen copy
# cannot make new subkeys or extend the key. A whole secret key (`gpg
# --export-secret-keys`) still imports, with a warning: the key in use until
# the owner makes the signing subkeys is a primary key alone.
#
# KEY_NAME names the secret in messages (default REPO_SIGNING_SUBKEY).
# KEY_FPR is the primary fingerprint the key must have (default
# REPO_KEY_FPR of repo.conf). EXPORT_TO writes the least that signs, for a
# program that keeps its own keyring (iso/build.sh's medium key): the
# secret subkeys only when there is a secret signing subkey, else the key.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
NAME=${KEY_NAME:-REPO_SIGNING_SUBKEY}
FPR=${KEY_FPR:-$REPO_KEY_FPR}
err() { printf '::error::%s\n' "$*"; exit 1; }
[[ $FPR =~ ^[0-9A-F]{40}$ ]] || err "the key's fingerprint ($FPR) is not a fingerprint"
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
if awk -F: '$1 == "sec" && $15 !~ /^#/ { found = 1 } END { exit !found }' <<<"$cols"; then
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
printf 'import-signing-key: %s is %s (%s)\n' "$NAME" "$FPR" "$(tr '\n' ' ' <<<"$signers" | sed 's/ $//')"
