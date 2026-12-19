#!/usr/bin/env bash
# Check a built simurvan-keyring package before a key signs it (ADR 0145):
# the job that signs builds nothing, so it holds what the keyless build
# handed it to this checkout instead of trusting it.
#
#   packaging/check-keyring-package.sh PACKAGE
#
# The package must be this checkout's simurvan-keyring (name, version and
# arch of packaging/simurvan-keyring/PKGBUILD) and hold nothing but its
# metadata, the install script of this checkout, and the four keyring
# files: simurvan-trusted listing exactly REPO_TRUSTED_FPRS (`FPR:4:`),
# simurvan-revoked exactly REPO_REVOKED_FPRS, simurvan.gpg exactly the keys
# of simurvan.asc (the same bytes as gpg exports them from this checkout),
# and simurvan.expires a time or `never`. Needs tar with zstd, gpg, cmp.
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'check-keyring-package: %s\n' "$*" >&2; exit 1; }
(($# == 1)) || die "usage: check-keyring-package.sh PACKAGE"
pkg=$1
[[ -f $pkg && ! -L $pkg ]] || die "$pkg: no such file"

ver=$(bash -c '. "$1"; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$HERE/simurvan-keyring/PKGBUILD")
want=simurvan-keyring-$ver-any.pkg.tar.zst
[[ $(basename -- "$pkg") == "$want" ]] || die "$(basename -- "$pkg"): not $want, the keyring this checkout builds"

work=$(mktemp -d)
trap 'gpgconf --homedir "$work/a" --kill all 2>/dev/null; gpgconf --homedir "$work/b" --kill all 2>/dev/null; rm -rf -- "$work"' EXIT

# Every member, by type and name, before anything is extracted.
K=usr/share/pacman/keyrings
listing=$(tar -I zstd -tvf "$pkg") || die "$pkg: not a zstd tar archive"
files=$(awk '{ print substr($1, 1, 1) " " $NF }' <<<"$listing" | sed 's|/$||' | sort)
expected=$(printf '%s\n' "- .BUILDINFO" "- .INSTALL" "- .MTREE" "- .PKGINFO" \
    "d usr" "d usr/share" "d usr/share/pacman" "d $K" \
    "- $K/simurvan-revoked" "- $K/simurvan-trusted" "- $K/simurvan.expires" "- $K/simurvan.gpg" | sort)
[[ $files == "$expected" ]] || die "$want holds other files than the keyring's: $(diff <(printf '%s\n' "$expected") <(printf '%s\n' "$files") | sed -n 's/^[<>] //p' | tr '\n' ',' | sed 's/,$//')"
mkdir -p "$work/x"
tar -I zstd -xf "$pkg" -C "$work/x" --no-same-owner --no-same-permissions

info() { sed -n "s/^$1 = //p" "$work/x/.PKGINFO"; }
[[ $(info pkgname) == simurvan-keyring && $(info pkgver) == "$ver" && $(info arch) == any ]] ||
    die "$want: .PKGINFO says $(info pkgname) $(info pkgver) $(info arch)"
cmp -s "$work/x/.INSTALL" "$HERE/simurvan-keyring/simurvan-keyring.install" ||
    die "$want: its install script is not packaging/simurvan-keyring/simurvan-keyring.install"

lines() { local f; for f in $1; do printf "%s$2\n" "$f"; done; }
[[ $(<"$work/x/$K/simurvan-trusted") == "$(lines "$REPO_TRUSTED_FPRS" ':4:')" ]] ||
    die "$want: simurvan-trusted is not REPO_TRUSTED_FPRS ($REPO_TRUSTED_FPRS)"
[[ $(<"$work/x/$K/simurvan-revoked") == "$(lines "$REPO_REVOKED_FPRS" '')" ]] ||
    die "$want: simurvan-revoked is not REPO_REVOKED_FPRS (${REPO_REVOKED_FPRS:-none})"
[[ $(<"$work/x/$K/simurvan.expires") =~ ^([0-9]+|never)$ ]] ||
    die "$want: simurvan.expires holds '$(<"$work/x/$K/simurvan.expires")'"

# The keys: the same as this checkout's, packet for packet.
install -d -m 700 "$work/a" "$work/b"
GNUPGHOME=$work/a gpg --batch --quiet --import "$work/x/$K/simurvan.gpg" 2>/dev/null || die "$want: simurvan.gpg is not OpenPGP keys"
GNUPGHOME=$work/b gpg --batch --quiet --import "$HERE/simurvan-keyring/simurvan.asc" 2>/dev/null || die "cannot read simurvan.asc"
prim() { GNUPGHOME=$1 gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }' | sort; }
# shellcheck disable=SC2086  # one word per fingerprint
listed=$(printf '%s\n' $REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS | sort)
[[ $(prim "$work/a") == "$listed" ]] ||
    die "$want: simurvan.gpg holds $(prim "$work/a" | tr '\n' ' ')not the keys repo.conf names ($(tr '\n' ' ' <<<"$listed" | sed 's/ $//'))"
# shellcheck disable=SC2086  # one word per fingerprint
cmp -s <(GNUPGHOME=$work/a gpg --batch --export $listed) <(GNUPGHOME=$work/b gpg --batch --export $listed) ||
    die "$want: simurvan.gpg's keys are not packet for packet those of simurvan.asc"
printf 'check-keyring-package: %s trusts %s, revokes %s\n' "$want" "$REPO_TRUSTED_FPRS" "${REPO_REVOKED_FPRS:-nothing}"
