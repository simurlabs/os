#!/usr/bin/env bash
# An aarch64 root filesystem from the pinned copy (ADR 0016), for the e2e
# VM: pacstrap with simurvan-core and simurvan-extra only, signatures
# required, trusting only the key the copy was signed with.
#
#   KEY_FPR=... [SIMURVAN_REPO=DIR] packaging/aarch64-rootfs.sh WORK ROOTFS PACKAGE...
#
# WORK is the work directory of packaging/aarch64-snapshot.sh after
# `repos`, prepared as root in a protected directory. ROOTFS must be new.
# The public key KEY_FPR must be in gpg's keyring (GNUPGHOME).
# SIMURVAN_REPO is a directory holding a [simurvan] repository built for
# aarch64 (packaging/build-aarch64.sh, then make-repo.sh), signed with the
# same key; pacstrap then reads it before the copy (ADR 0018, step 5).
# Like WORK, its parent directories must let pacman's download user through
# (WORK/repo/simurvan does).
# Needs root, pacstrap (arch-install-scripts) and an aarch64 host.

set -Eeuo pipefail
shopt -s inherit_errexit

die() { printf 'aarch64-rootfs: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

W=${1:?WORK}
ROOTFS=${2:?ROOTFS}
shift 2
(($#)) || die "no packages given"
((EUID == 0)) || die "run as root"
[[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
command -v pacstrap >/dev/null || die "pacstrap (arch-install-scripts) is missing"
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=aarch64-workspace.sh
source "$HERE/aarch64-workspace.sh"
W=$(aarch64_path "$W")
[[ $W != / ]] || die "WORK cannot be /"
aarch64_check_dir "$W"
aarch64_check_repo "$W/repo"
for r in core extra; do
    [[ -f $W/repo/$r/simurvan-$r.db.tar.gz.sig ]] || die "no signed simurvan-$r in $W (run aarch64-snapshot.sh repos)"
done
own=''
if [[ -n ${SIMURVAN_REPO:-} ]]; then
    own=$(aarch64_path "$SIMURVAN_REPO")
    [[ $own != / ]] || die "SIMURVAN_REPO cannot be /"
    aarch64_check_repo "$own"
    [[ -f $own/simurvan.db.tar.gz.sig ]] || die "no signed simurvan database in $own (make-repo.sh)"
fi

ROOTFS=$(aarch64_path "$ROOTFS")
aarch64_check_dir "${ROOTFS%/*}" parent
umask 022
mkdir -- "$ROOTFS" || die "ROOTFS must be a new directory: $ROOTFS"

c=$W/client
rm -rf -- "$c"
mkdir -p -- "$c/cache"
# pacman's own keyring for this install: our key and nothing else.
pacman-key --gpgdir "$c/gnupg" --init >/dev/null 2>&1
gpg --batch --armor --export "$KEY_FPR" >"$c/key.asc"
[[ -s $c/key.asc ]] || die "no public key $KEY_FPR in gpg's keyring"
pacman-key --gpgdir "$c/gnupg" --add "$c/key.asc" >/dev/null 2>&1
pacman-key --gpgdir "$c/gnupg" --lsign-key "$KEY_FPR" >/dev/null 2>&1
cat >"$c/pacman.conf" <<CONF
[options]
Architecture = aarch64
SigLevel = Required
LocalFileSigLevel = Required
GPGDir = $c/gnupg
CacheDir = $c/cache
${own:+
[simurvan]
Server = file://$own
}
[simurvan-core]
Server = file://$W/repo/core

[simurvan-extra]
Server = file://$W/repo/extra
CONF
# pacman downloads as an unprivileged user.
chmod -R a+rX "$W/repo"
chmod a+x "$W"
if [[ -n $own ]]; then
    chmod -R a+rX "$own"
fi
# -c: the cache above, not the target's; -G, -M: none of the host's keyring
# or mirror list.
pacstrap -C "$c/pacman.conf" -c -G -M "$ROOTFS" "$@"
# The cache holds a second copy of every package the root was made from
# (the copy itself is in $W/repo); nothing reads it again, and the runner's
# disk is what the build after it runs out of (rustc: "No space left on
# device", Packages (aarch64) on cbfddee2). The keyring and pacman.conf beside
# it stay: build-aarch64.sh and the E2E still read them.
rm -rf -- "$c/cache"
say "root filesystem: $(du -sh -- "$ROOTFS" | cut -f1), from the pinned copy only${own:+ and [simurvan] from $own}"
