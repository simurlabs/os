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
# and simurvan.expires a time or `never`. Needs python3, tar, zstd, gpg, cmp.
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

# makepkg writes these short paths as plain ustar headers. Reject extensions
# before parsing members: pacman must not see overriding paths or attributes.
K=usr/share/pacman/keyrings
zstd -dc -- "$pkg" >"$work/archive" || die "$want: not a zstd archive"
python3 - "$work/archive" "$K" <<'PYTHON' || die "$want: invalid keyring archive"
import sys
import tarfile

archive, keyrings = sys.argv[1:]
directories = ("usr", "usr/share", "usr/share/pacman", keyrings)
files = (".BUILDINFO", ".INSTALL", ".MTREE", ".PKGINFO")
files += tuple(f"{keyrings}/{name}" for name in (
    "simurvan-revoked", "simurvan-trusted", "simurvan.expires", "simurvan.gpg",
))
expected = {name: (tarfile.DIRTYPE, 0o755) for name in directories}
expected.update({name: (tarfile.REGTYPE, 0o644) for name in files})

block = tarfile.BLOCKSIZE
end = bytes(block)
with open(archive, "rb") as stream:
    while (header := stream.read(block)) != end:
        if (header[257:265] != b"ustar\0" b"00"
                or header[156:157] not in (tarfile.REGTYPE, tarfile.DIRTYPE)
                or any(header[345:500])):
            sys.exit("expected a plain ustar file or directory")
        try:
            member = tarfile.TarInfo.frombuf(header, "ascii", "strict")
        except (tarfile.HeaderError, UnicodeError):
            sys.exit("invalid ustar header")
        name = member.name
        raw_name = header[:100].split(b"\0", 1)[0].decode("ascii")
        names = (name, name + "/") if member.type == tarfile.DIRTYPE else (name,)
        if raw_name not in names or expected.pop(name, None) != (member.type, member.mode):
            sys.exit(f"unexpected member, type or mode: {raw_name!r}")
        if (member.uid != 0 or member.gid != 0
                or member.uname not in ("root", "") or member.gname not in ("root", "")
                or member.linkname or member.size < 0
                or (member.type == tarfile.DIRTYPE and member.size != 0)):
            sys.exit(f"unexpected ownership or attributes: {name!r}")
        stream.seek((member.size + block - 1) // block * block, 1)
    if stream.read(block) != end or any(any(chunk) for chunk in iter(lambda: stream.read(65536), b"")):
        sys.exit("invalid end of tar archive")
if expected:
    sys.exit(f"missing keyring members: {', '.join(expected)}")
PYTHON
mkdir -p "$work/x"
tar -xf "$work/archive" -C "$work/x" --no-same-owner --no-same-permissions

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
