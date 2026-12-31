#!/usr/bin/env bash
# simurvan:lane arch
# simurvan:exclusive
# The signed repository, end to end, with a throwaway key: build the
# packages, publish them into a local repository (packaging/make-repo.sh),
# trust the key the way the keyring package does, and check that pacman
# installs from it, and refuses a changed package, a changed database and
# an unsigned package. Runs as root on Arch Linux (CI container); changes
# the machine's pacman setup: never run it on yours.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
# shellcheck source=tamper.sh
source "$ROOT/tests/tamper.sh"
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
refuse() { # refuse <name> <cmd...>: the command must fail, for the right reason
    local name=$1 out
    shift
    if out=$("$@" 2>&1) || ! grep -qiE 'signature|PGP|corrupted|invalid|missing|trust|[.]sig' <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
work=$(mktemp -d)
export GNUPGHOME=$work/gnupg
install -d -m700 "$GNUPGHOME"
gpg --batch --quick-gen-key --passphrase '' "simurvan repo test <test@simurvan.invalid>" ed25519 sign never 2>/dev/null
KEY_FPR=$(gpg --with-colons --list-keys test@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
export KEY_FPR
check "throwaway key" test -n "$KEY_FPR"

sed -i -E 's/^[[:space:]]*NoExtract/#&/' /etc/pacman.conf
pacman -S --needed --noconfirm snapper btrfs-progs pacman-contrib fakeroot >/dev/null
# simurvan's version counts every commit (audit SH-17): a depth-1 checkout
# (CI's) gets its whole history first.
(cd "$ROOT" && bash packaging/fetch-history.sh) || { echo "FAIL the checkout's history (packaging/fetch-history.sh)"; exit 1; }
"$ROOT/packaging/build-packages.sh" "$work/pkgs" >/dev/null || { echo "FAIL build"; exit 1; }
repo=$work/repo
# pacman downloads as its own unprivileged user (DownloadUser): the
# repository must be readable by it, as a web server's would be.
chmod 755 "$work"
check "publish into a signed repository" "$ROOT/packaging/make-repo.sh" "$repo" "$work"/pkgs/simurvan-*.pkg.tar.zst
check "the database is signed" test -s "$repo/$REPO_NAME.db.tar.gz.sig"
chmod -R a+rX "$repo"

# Trust the key in pacman's keyring (what the keyring package does with
# pacman-key --populate) and add the repository in front of Arch's.
pacman-key --init >/dev/null 2>&1
gpg --armor --export "$KEY_FPR" >"$work/pub.asc"
pacman-key --add "$work/pub.asc" >/dev/null 2>&1
pacman-key --lsign-key "$KEY_FPR" >/dev/null 2>&1
cp /etc/pacman.conf "$work/pacman.conf.orig"
# This machine's repository is the local one: /etc/simurvan/repo.conf, the
# same file a user would use for a local mirror. The packaged
# pacman-repo.sh writes the section, and the package's own install script
# keeps it pointing here.
install -d /etc/simurvan
printf 'REPO_URL=file://%s\nREPO_MIRRORS=""\nCHANNEL_MIRRORS=""\nREPO_CHANNEL=%s\n' "$work" "$(basename "$repo")" >/etc/simurvan/repo.conf
check "pacman-repo.sh adds the local repository" bash "$ROOT/packaging/pacman-repo.sh" /etc/pacman.conf
check "pacman syncs the signed database" pacman -Sy
# simurvan-themes (ADR 0401) is built from another repository and is not
# in this test's repository: pacman takes it as installed, so simurvan's
# own install is what is tested here.
THEMES=(--assume-installed simurvan-themes)
check "and installs simurvan from it" pacman -S --noconfirm "${THEMES[@]}" "$REPO_NAME/simurvan"
check "from the simurvan repository" bash -c "pacman -Si $REPO_NAME/simurvan | grep -q '^Repository *: $REPO_NAME'"
pacman -R --noconfirm simurvan >/dev/null 2>&1
rm -rf /var/cache/pacman/pkg/simurvan-*

# A package changed after signing: the file pacman fetches for simurvan.
pkg=$(compgen -G "$repo/simurvan-[0-9]*.pkg.tar.zst" | head -n1)
# pacman -Sp prints where it would fetch it from (the dependencies are
# installed: the line is simurvan's), so the test changes that very file.
loc=$(pacman -Sp --print-format %l "${THEMES[@]}" "$REPO_NAME/simurvan" 2>&1)
check "the package changed is the one pacman installs" test "${loc##*/}" = "${pkg##*/}"
cp -- "$pkg" "$work/good.pkg"
# Same size, one byte different: only the checksum and signature catch it.
# The byte really differs (tests/tamper.sh): a fixed value can be the one
# already there, and pacman then rightly installs the unchanged package.
tamper "$pkg" 4096
# shellcheck disable=SC2016
check "the package is changed, at one byte" bash -c '[[ $(cmp -l -- "$1" "$2" | wc -l) == 1 ]]' _ "$pkg" "$work/good.pkg"
refuse "a changed package is refused" pacman -S --noconfirm "${THEMES[@]}" "$REPO_NAME/simurvan"
cp -- "$work/good.pkg" "$pkg"
rm -rf /var/cache/pacman/pkg/simurvan-*

# A package with no signature at all.
mv -- "$pkg.sig" "$work/good.sig"
refuse "an unsigned package is refused" pacman -S --noconfirm "${THEMES[@]}" "$REPO_NAME/simurvan"
mv -- "$work/good.sig" "$pkg.sig"
rm -rf /var/cache/pacman/pkg/simurvan-*

# A database changed after signing.
cp -- "$repo/$REPO_NAME.db.tar.gz" "$work/good.db"
tamper "$repo/$REPO_NAME.db.tar.gz" 64
# shellcheck disable=SC2016
check "the database is changed, at one byte" bash -c '[[ $(cmp -l -- "$1" "$2" | wc -l) == 1 ]]' _ "$repo/$REPO_NAME.db.tar.gz" "$work/good.db"
refuse "a changed database is refused" pacman -Syy
cp -- "$work/good.db" "$repo/$REPO_NAME.db.tar.gz"
check "the good database syncs again" pacman -Syy

# A key nobody trusts.
gpg --batch --quick-gen-key --passphrase '' "stranger <x@simurvan.invalid>" ed25519 sign never 2>/dev/null
other=$(gpg --with-colons --list-keys x@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
gpg --batch --yes --local-user "$other" --detach-sign --no-armor --output "$pkg.sig" "$pkg"
refuse "a package signed by an untrusted key is refused" pacman -S --noconfirm "${THEMES[@]}" "$REPO_NAME/simurvan"

cp "$work/pacman.conf.orig" /etc/pacman.conf
rm -f /etc/simurvan/repo.conf
rm -rf -- "$work"
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
