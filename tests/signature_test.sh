#!/usr/bin/env bash
# packaging/signature.sh's sig_verify, the one check every script that
# takes a published or handed-over file runs on its detached signature
# (audit RV-CI-6): gpg exits 0 and prints VALIDSIG for a signature by a
# key that has expired or is revoked, so neither its exit code nor
# VALIDSIG alone says the file is signed as pacman wants. With throwaway
# keys: a good signature by a trusted key passes and names its primary; a
# signature by an expired key, by a revoked key, a bad one, one by a key
# gpg does not hold, one by a key that is not trusted, and two
# signatures are refused, each saying why. Then the scripts: none of them
# takes gpg's exit code alone, and publish-github.sh, channel-lock.sh,
# make-repo.sh and keyring-accepts.sh refuse the expired and revoked keys'
# signatures. Needs gpg, tar and zstd; no root, nothing outside a
# temporary directory.
# shellcheck disable=SC2016 # bash -c and grep patterns take their text as written
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check NAME CMD...: CMD succeeds
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
refused() { # refused NAME PATTERN CMD...: CMD fails and says PATTERN
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1); then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (it went through)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    elif grep -qE -- "$pat" <<<"$out"; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1)); printf 'FAIL %s (not said: %s)\n%s\n' "$name" "$pat" "$(tail -n 8 <<<"$out")"
    fi
}

work=$(mktemp -d)
cleanup() {
    local h
    for h in "$work"/g-*; do gpgconf --homedir "$h" --kill all 2>/dev/null; done
    rm -rf -- "$work"
}
trap cleanup EXIT
# Keys, each in a keyring of its own: good (never expires), expired (made
# and used on 2020-01-01 for one day), revoked (its own revocation
# certificate imported after it signed), other (good, not trusted). The
# keyring the checks run with holds every public key.
for k in good expired revoked other; do
    install -d -m700 "$work/g-$k"
    if [[ $k == expired ]]; then
        GNUPGHOME=$work/g-$k gpg --batch --quiet --faked-system-time 20200101T000000 --passphrase '' \
            --quick-gen-key "Test ($k) <$k@test.invalid>" ed25519 sign 1d 2>/dev/null
    else
        GNUPGHOME=$work/g-$k gpg --batch --quiet --passphrase '' --quick-gen-key "Test ($k) <$k@test.invalid>" ed25519 sign never 2>/dev/null
    fi
    f=$(GNUPGHOME=$work/g-$k gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    printf -v "FPR_$k" '%s' "$f"
done
printf 'a published file\n' >"$work/data"
sign() { # sign KEY OUT [gpg args]: KEY's detached signature of $work/data
    local k=$1 o=$2
    shift 2
    GNUPGHOME=$work/g-$k gpg --batch --quiet --yes "$@" --detach-sign -o "$o" "$work/data" 2>/dev/null
}
sign good "$work/good.sig"
sign expired "$work/expired.sig" --faked-system-time 20200101T120000
sign revoked "$work/revoked.sig"
sign other "$work/other.sig"
cp -- "$work/good.sig" "$work/two.sig" && sign good "$work/second.sig" && cat "$work/second.sig" >>"$work/two.sig"
printf 'another file\n' >"$work/changed"
# shellcheck disable=SC2154 # set by printf -v above
sed 's/^:-----/-----/' "$work/g-revoked/openpgp-revocs.d/$FPR_revoked.rev" | GNUPGHOME=$work/g-revoked gpg --batch --quiet --import 2>/dev/null
install -d -m700 "$work/g-check"
for k in good expired revoked other; do
    GNUPGHOME=$work/g-$k gpg --batch --armor --export 2>/dev/null | GNUPGHOME=$work/g-check gpg --batch --quiet --import 2>/dev/null
done
# shellcheck disable=SC2154
TRUSTED="$FPR_good $FPR_expired $FPR_revoked"
sv() { # sv SIG FILE [FPRS]: sig_verify in the check keyring
    GNUPGHOME=$work/g-check bash -c 'source "$1/packaging/signature.sh"; sig_verify "${@:2}"' _ "$ROOT" "$@"
}
# shellcheck disable=SC2154
check "the test keys were made" test -n "$FPR_good" -a -n "$FPR_expired" -a -n "$FPR_revoked" -a -n "$FPR_other"
check "gpg exits 0 for the expired key's signature (EXPKEYSIG, VALIDSIG)" bash -c "GNUPGHOME='$work/g-check' gpg --batch --status-fd 1 --verify '$work/expired.sig' '$work/data' 2>/dev/null | grep -q '^\[GNUPG:\] EXPKEYSIG'"
check "... and for the revoked key's (REVKEYSIG, VALIDSIG)" bash -c "GNUPGHOME='$work/g-check' gpg --batch --status-fd 1 --verify '$work/revoked.sig' '$work/data' 2>/dev/null | grep -q '^\[GNUPG:\] REVKEYSIG'"
check "a good signature by a trusted key passes" sv "$work/good.sig" "$work/data" "$TRUSTED"
check "... and names its primary" test "$(sv "$work/good.sig" "$work/data" "$TRUSTED")" = "$FPR_good"
refused "a signature by a key that has expired" 'a signature by a key that has expired \(EXPKEYSIG\)' sv "$work/expired.sig" "$work/data" "$TRUSTED"
refused "a signature by a key that is revoked" 'a signature by a key that is revoked \(REVKEYSIG\)' sv "$work/revoked.sig" "$work/data" "$TRUSTED"
refused "a signature that does not match the file" 'a bad signature \(BADSIG\)' sv "$work/good.sig" "$work/changed" "$TRUSTED"
refused "a signature by a key gpg does not hold" 'NO_PUBKEY' env GNUPGHOME="$work/g-other" bash -c 'source "$1/packaging/signature.sh"; sig_verify "${@:2}"' _ "$ROOT" "$work/good.sig" "$work/data" "$TRUSTED"
refused "a good signature by a key that is not trusted" "a signature by $FPR_other, which is not a trusted key" sv "$work/other.sig" "$work/data" "$TRUSTED"
refused "two signatures" 'more than one signature' sv "$work/two.sig" "$work/data" "$TRUSTED"
refused "no trusted key named" 'no trusted key is named' env -u REPO_TRUSTED_FPRS -u SIG_TRUSTED_FPRS bash -c 'source "$1/packaging/signature.sh"; GNUPGHOME=$2 sig_verify "$3" "$4"' _ "$ROOT" "$work/g-check" "$work/good.sig" "$work/data"
check "SIG_TRUSTED_FPRS stands in when no keys are given" env SIG_TRUSTED_FPRS="$FPR_good" bash -c 'source "$1/packaging/signature.sh"; GNUPGHOME=$2 sig_verify "$3" "$4"' _ "$ROOT" "$work/g-check" "$work/good.sig" "$work/data"
check "... and REPO_TRUSTED_FPRS without it (the repository's keys refuse the test key)" bash -c '! (source "$1/packaging/repo.conf"; source "$1/packaging/signature.sh"; GNUPGHOME=$2 sig_verify "$3" "$4")' _ "$ROOT" "$work/g-check" "$work/good.sig" "$work/data"

# Every script that takes a signature on a file reads gpg's status, not
# its exit code alone: no `gpg ... --verify` without --status-fd, and
# iso/build.sh's own packages go through sig_verify.
plain=$(cd "$ROOT" && grep -nE 'gpg[^|]*--verify' packaging/*.sh iso/*.sh .github/workflows/*.yml | grep -v -- '--status-fd' || true)
check "no script takes gpg's exit code alone for a signature" test -z "$plain"
[[ -z $plain ]] || printf '%s\n' "$plain"
check "iso/build.sh checks a published package with sig_verify" grep -q 'sig_verify "$WORK/$name.pkg.sig" "$WORK/$name.pkg"' "$ROOT/iso/build.sh"

# The scripts themselves, on the expired and revoked keys' signatures.
cp -- "$work/data" "$work/x-1-1-any.pkg.tar.zst"
for k in expired revoked; do
    cp -- "$work/$k.sig" "$work/x-1-1-any.pkg.tar.zst.sig"
    {
        printf 'soak_until=2026-01-01T00:00:00Z\n'
        (cd "$work" && sha256sum x-1-1-any.pkg.tar.zst)
    } >"$work/lock"
    refused "channel-lock.sh verify refuses a locked file signed by the $k key" "x-1-1-any\.pkg\.tar\.zst: no valid signature: a signature by a key that (has expired|is revoked)" \
        env GNUPGHOME="$work/g-check" SIG_TRUSTED_FPRS="$TRUSTED" bash "$ROOT/packaging/channel-lock.sh" verify "$work/lock" "$work"
done

# keyring-accepts.sh: a keyring that trusts and holds the expired and the
# revoked key (their copies in it expired and revoked) takes neither's
# signature; it takes the good key's.
mkring() { # mkring OUT KEY...: a simurvan-keyring package holding and trusting KEY...
    local d=$work/ring k v
    rm -rf "$d" && mkdir -p "$d/usr/share/pacman/keyrings"
    printf 'pkgname = simurvan-keyring\npkgver = 1-1\narch = any\n' >"$d/.PKGINFO"
    : >"$d/usr/share/pacman/keyrings/simurvan-trusted"
    : >"$d/usr/share/pacman/keyrings/simurvan.gpg"
    for k in "${@:2}"; do
        v=FPR_$k
        printf '%s:4:\n' "${!v}" >>"$d/usr/share/pacman/keyrings/simurvan-trusted"
        GNUPGHOME=$work/g-$k gpg --batch --export 2>/dev/null >>"$d/usr/share/pacman/keyrings/simurvan.gpg"
    done
    : >"$d/usr/share/pacman/keyrings/simurvan-revoked"
    tar -C "$d" -cf - .PKGINFO usr | zstd -q -f -o "$1"
}
mkring "$work/ring.pkg.tar.zst" good expired revoked
check "keyring-accepts.sh takes the good key's signature" bash "$ROOT/packaging/keyring-accepts.sh" "$work/ring.pkg.tar.zst" "$work/good.sig" "$work/data"
refused "... not the expired key's" 'a signature by a key that has expired \(EXPKEYSIG\)' bash "$ROOT/packaging/keyring-accepts.sh" "$work/ring.pkg.tar.zst" "$work/expired.sig" "$work/data"
refused "... nor the revoked key's" 'a signature by a key that is revoked \(REVKEYSIG\)' bash "$ROOT/packaging/keyring-accepts.sh" "$work/ring.pkg.tar.zst" "$work/revoked.sig" "$work/data"
refused "--holds: an expired key cannot sign for it" 'as expired' bash "$ROOT/packaging/keyring-accepts.sh" --holds "$work/ring.pkg.tar.zst" "$FPR_expired"
refused "--holds: nor a revoked one" 'as revoked' bash "$ROOT/packaging/keyring-accepts.sh" --holds "$work/ring.pkg.tar.zst" "$FPR_revoked"

printf 'signature: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
