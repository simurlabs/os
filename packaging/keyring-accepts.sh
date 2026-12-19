#!/usr/bin/env bash
# Would a machine whose [simurvan] keys are this simurvan-keyring take these
# signatures? (ADR 0145, docs/KEY-ROTATION.md)
#
#   packaging/keyring-accepts.sh KEYRING SIG FILE [SIG FILE...]
#   packaging/keyring-accepts.sh --holds KEYRING FPR [SIGNING_FPR]
#
# pacman-key --populate takes the keyring's simurvan.gpg, trusts the
# primaries simurvan-trusted lists and disables those simurvan-revoked
# lists. pacman then refuses a database or package whose signature is by a
# key that keyring does not hold (NO_PUBKEY: a signing subkey it has not
# shipped yet), by one it holds but does not trust, or by a key or subkey
# its copy says has expired or is revoked, whatever gpg's exit code says.
#
# The first form holds each SIG over its FILE to exactly those keys:
# packaging/signature.sh's rule (one good signature, none by an expired or
# revoked key), its primary in simurvan-trusted and not in
# simurvan-revoked. The second says the keyring can take a signature by the
# key FPR before anything is signed with it: FPR is trusted and not
# revoked, and the keyring holds its signing key SIGNING_FPR (a subkey, or
# FPR itself for a primary that signs; FPR when not given), neither
# expired nor revoked there, able to sign. Either prints why it would not
# and exits 1. Needs tar with zstd and gpg.
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=signature.sh
source "$HERE/signature.sh"
die() { printf 'keyring-accepts: %s\n' "$*" >&2; exit 1; }

holds=0
if [[ ${1:-} == --holds ]]; then
    holds=1
    shift
fi
pkg=${1:?KEYRING}
shift
name=$(basename -- "$pkg")
[[ -f $pkg ]] || die "$name: no such file"
if ((holds)); then
    (($# == 1 || $# == 2)) || die "usage: keyring-accepts.sh --holds KEYRING FPR [SIGNING_FPR]"
else
    (($# > 0 && $# % 2 == 0)) || die "usage: keyring-accepts.sh KEYRING SIG FILE [SIG FILE...]"
fi

work=$(mktemp -d)
trap 'gpgconf --homedir "$work/g" --kill all 2>/dev/null; rm -rf -- "$work"' EXIT
K=usr/share/pacman/keyrings
mkdir -p "$work/x"
install -d -m 700 "$work/g"
tar -I zstd -xf "$pkg" -C "$work/x" --no-same-owner --no-same-permissions \
    "$K/simurvan.gpg" "$K/simurvan-trusted" "$K/simurvan-revoked" 2>/dev/null ||
    die "$name: not a simurvan-keyring package (no $K/simurvan.gpg, simurvan-trusted and simurvan-revoked in it)"
# simurvan-trusted is FPR:4: per line, simurvan-revoked FPR per line
# (pacman-key's formats).
trusted=$(awk -F: '$1 ~ /^[0-9A-Fa-f]{40}$/ { print toupper($1) }' "$work/x/$K/simurvan-trusted")
revoked=$(awk -F: '$1 ~ /^[0-9A-Fa-f]{40}$/ { print toupper($1) }' "$work/x/$K/simurvan-revoked")
export GNUPGHOME=$work/g
gpg --batch --quiet --import "$work/x/$K/simurvan.gpg" 2>/dev/null ||
    die "$name: its simurvan.gpg is not OpenPGP keys"

if ((holds)); then
    fpr=${1^^} sfpr=${2:-$1}
    sfpr=${sfpr^^}
    grep -qxF -- "$fpr" <<<"$trusted" || die "$name does not trust $fpr (its simurvan-trusted: $(tr '\n' ' ' <<<"$trusted" | sed 's/ $//'))"
    ! grep -qxF -- "$fpr" <<<"$revoked" || die "$name revokes $fpr"
    cols=$(gpg --batch --with-colons --list-keys -- "$fpr" 2>/dev/null) || die "$name does not hold the key $fpr"
    [[ $(awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; exit }' <<<"$cols") == "$fpr" ]] ||
        die "$name holds no primary key $fpr"
    # The record (pub or sub) whose fpr line is SIGNING_FPR: field 2 is
    # its validity (e expired, r revoked, d disabled, i invalid), field 12
    # its capabilities (s: signs).
    rec=$(awk -F: -v f="$sfpr" '$1 == "pub" || $1 == "sub" { r = $1 ":" $2 ":" $12; next }
        $1 == "fpr" && $10 == f { print r; exit }' <<<"$cols")
    [[ -n $rec ]] || die "$name holds $fpr without its signing key $sfpr: a machine with it would refuse a signature by $sfpr (NO_PUBKEY)"
    IFS=: read -r _ validity caps <<<"$rec"
    [[ $validity != [erdi] ]] || die "$name holds $sfpr as $(case $validity in e) echo expired ;; r) echo revoked ;; *) echo unusable ;; esac): a machine with it would refuse its signatures"
    [[ $caps == *s* ]] || die "$name holds $sfpr as a key that does not sign"
    printf 'keyring-accepts: %s trusts %s and holds its signing key %s\n' "$name" "$fpr" "$sfpr"
    exit 0
fi

while (($#)); do
    sig=$1 file=$2
    shift 2
    rc=0
    status=$(gpg --batch --status-fd 1 --verify -- "$sig" "$file" 2>/dev/null) || rc=$?
    # gpg says ERRSIG and NO_PUBKEY for a key it does not hold: name it.
    if k=$(awk '$1 == "[GNUPG:]" && $2 == "NO_PUBKEY" { print $3; exit }' <<<"$status") && [[ -n $k ]]; then
        die "$(basename -- "$sig"): signed by the key $k, which $name does not hold (NO_PUBKEY); a machine holding it would refuse it"
    fi
    if ! signer=$(sig_signer "$status"); then
        die "$(basename -- "$sig"): $signer; a machine holding $name would refuse it"
    fi
    ((rc == 0)) || die "$(basename -- "$sig"): gpg refuses it (exit $rc); a machine holding $name would too"
    grep -qxF -- "$signer" <<<"$trusted" ||
        die "$(basename -- "$sig"): signed by $signer, which $name does not trust; a machine holding it would refuse it"
    ! grep -qxF -- "$signer" <<<"$revoked" ||
        die "$(basename -- "$sig"): signed by $signer, which $name revokes; a machine holding it would refuse it"
done
printf 'keyring-accepts: %s takes every signature given\n' "$name"
