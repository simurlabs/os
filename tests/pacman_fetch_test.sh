#!/usr/bin/env bash
# simurvan:lane arch
# packaging/pacman-fetch.sh (ADR 0019) against a local stand-in for a live
# mirror and the archive, served over HTTP: the mirror has a package but
# answers 404 for its .sig, as fastly.mirror.pkgbuild.com did for
# clonezilla-5.20.10-1 on 2026-11-29. pacman alone fails; pacman-fetch
# falls back to the archive, and what it downloaded installs with no
# network at all and with signatures required. A broken archive, a wrong
# signature and a configuration with no package cache still fail.
# Needs root, pacman, repo-add, bsdtar, zstd, gpg and python3 (CI's Arch
# container); writes only to a temporary directory.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
FETCH=$ROOT/packaging/pacman-fetch.sh
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, with pattern in its output
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
expect_out() { # expect_out <name> <pattern> <cmd...>: must succeed, with pattern in its output
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) && grep -qE -- "$pat" <<<"$out"; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}

((EUID == 0)) || { echo "run as root (pacman)"; exit 1; }
for t in pacman repo-add bsdtar zstd gpg python3; do
    command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }
done

w=$(mktemp -d)
srv=''
cleanup() { [[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf -- "$w"; }
trap cleanup EXIT

# A throwaway signing key, trusted by a pacman keyring of its own.
export GNUPGHOME=$w/gnupg
mkdir -p "$GNUPGHOME" && chmod 700 "$GNUPGHOME"
gpg --batch --quiet --quick-gen-key --passphrase '' 'fetch test <fetch@simurvan.invalid>' ed25519 sign never 2>/dev/null
FPR=$(gpg --with-colons --list-keys fetch@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
gpg --batch --armor --export "$FPR" >"$w/key.asc"
pacman-key --gpgdir "$w/pgdir" --init >/dev/null 2>&1
pacman-key --gpgdir "$w/pgdir" --add "$w/key.asc" >/dev/null 2>&1
pacman-key --gpgdir "$w/pgdir" --lsign-key "$FPR" >/dev/null 2>&1

# Two packages, signed; the database carries their signatures (%PGPSIG%),
# like Arch's.
mkpkg() { # mkpkg NAME VERSION OUTDIR
    local d=$w/build/$1
    mkdir -p "$d/usr/share/$1"
    printf '%s %s\n' "$1" "$2" >"$d/usr/share/$1/version"
    cat >"$d/.PKGINFO" <<EOF
pkgname = $1
pkgbase = $1
pkgver = $2
pkgdesc = pacman-fetch test package
url = https://github.com/simurlabs/os
builddate = 1764374400
packager = fetch test <fetch@simurvan.invalid>
size = 16
arch = any
license = GPL-3.0-only
EOF
    (cd "$d" && bsdtar --uid 0 --gid 0 --uname root --gname root -cf - .PKGINFO usr | zstd -q -19 -o "$3/$1-$2-any.pkg.tar.zst")
    gpg --batch --yes --quiet --local-user "$FPR" --detach-sign -o "$3/$1-$2-any.pkg.tar.zst.sig" "$3/$1-$2-any.pkg.tar.zst"
}
A=alpha-1.0-1-any.pkg.tar.zst
B=beta-2.0-1-any.pkg.tar.zst
mkdir -p "$w/www/archive/t" "$w/www/mirror/t"
mkpkg alpha 1.0-1 "$w/www/archive/t"
mkpkg beta 2.0-1 "$w/www/archive/t"
# pacman downloads <file>.sig for every package when SigLevel requires
# package signatures, whether or not the database also carries them
# (dload.c), so the database here needs only the packages.
repo-add -q "$w/www/archive/t/t.db.tar.gz" "$w/www/archive/t/$A" "$w/www/archive/t/$B" >/dev/null 2>&1
check "the test database lists both packages" bash -c "bsdtar -tf '$w/www/archive/t/t.db.tar.gz' | grep -c '/desc\$' | grep -qx 2"

# The live mirror: both packages, alpha's signature, beta's missing.
mirror_state() { # mirror_state with-sig|without-sig
    rm -f -- "$w/www/mirror/t/"*
    cp -- "$w/www/archive/t/$A" "$w/www/archive/t/$A.sig" "$w/www/archive/t/$B" "$w/www/mirror/t/"
    [[ $1 == with-sig ]] && cp -- "$w/www/archive/t/$B.sig" "$w/www/mirror/t/"
    return 0
}
mirror_state without-sig

port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$w/www" >"$w/http.log" 2>&1 &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null "http://127.0.0.1:$port/archive/t/t.db" && break; sleep 0.1; done
H=http://127.0.0.1:$port

# The snapshot list as simurvan-snapshot writes it: cache first, then the
# archive; and pacman.conf including it.
cat >"$w/list" <<EOF
CacheServer = $H/mirror/\$repo
Server = $H/archive/\$repo
EOF
conf() { # conf FILE [no-cache]
    {
        printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\nLocalFileSigLevel = Required\n'
        printf 'DBPath = %s/db\nCacheDir = %s/cache\nGPGDir = %s/pgdir\nLogFile = %s/pacman.log\n' "$w" "$w" "$w" "$w"
        printf 'DisableDownloadTimeout\nParallelDownloads = 1\n\n[t]\n'
        # shellcheck disable=SC2016  # $repo is pacman's
        if [[ ${2:-} == no-cache ]]; then printf 'Server = %s/archive/$repo\n' "$H"; else printf 'Include = %s/list\n' "$w"; fi
    } >"$1"
}
conf "$w/pacman.conf"
conf "$w/pacman-nocache.conf" no-cache
mkdir -p "$w/db" "$w/cache"
check "sync the test repository" pacman --config "$w/pacman.conf" -Sy --noconfirm
fresh_cache() { rm -rf -- "$w/cache"; mkdir -p "$w/cache"; }

# 1. The bug, reproduced: pacman alone gives up on beta's signature.
fresh_cache
refuse "pacman alone fails on the mirror's missing .sig" "failed retrieving file '$B\.sig'" \
    pacman --config "$w/pacman.conf" -Sw --noconfirm alpha beta

# 2. pacman-fetch falls back to the archive.
fresh_cache
expect_out "pacman-fetch falls back to the archive" "archive only, after a package cache failed" \
    bash "$FETCH" --config "$w/pacman.conf" alpha beta
check "both packages are in the cache" test -s "$w/cache/$A" -a -s "$w/cache/$B"
check "beta is the archive's file" cmp -- "$w/cache/$B" "$w/www/archive/t/$B"
# Installs with the network gone and signatures required: the cache is
# complete and every file checks out.
kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null; srv=''
mkdir -p "$w/root"
cp -a -- "$w/db" "$w/db1"
check "installs offline, signatures required" \
    pacman --config "$w/pacman.conf" --root "$w/root" --dbpath "$w/db1" -S --noconfirm alpha beta
check "and the files are there" grep -qx 'beta 2.0-1' "$w/root/usr/share/beta/version"
python3 -m http.server "$port" --bind 127.0.0.1 --directory "$w/www" >>"$w/http.log" 2>&1 &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null "$H/archive/t/t.db" && break; sleep 0.1; done

# 3. A healthy mirror: one pass, from the caches.
mirror_state with-sig
fresh_cache
expect_out "healthy mirror: first pass" "downloaded \(package caches, then the archive\)" \
    bash "$FETCH" --config "$w/pacman.conf" alpha beta
mirror_state without-sig

# 4. The archive broken too: fails, says so, pacman's status.
fresh_cache
mv -- "$w/www/archive/t/$B" "$w/www/archive/t/$B.away"
refuse "mirror and archive both broken: fails" "the archive failed too" \
    bash "$FETCH" --config "$w/pacman.conf" alpha beta
mv -- "$w/www/archive/t/$B.away" "$w/www/archive/t/$B"

# 5. A changed package on the archive is still refused: trust is unchanged
# (the database's signature and checksum decide, as before).
fresh_cache
cp -- "$w/www/archive/t/$B" "$w/beta.good"
rm -f -- "$w/www/mirror/t/$B"   # beta only from the archive, changed
printf 'changed\n' >>"$w/build/beta/usr/share/beta/version"
(cd "$w/build/beta" && bsdtar --uid 0 --gid 0 -cf - .PKGINFO usr | zstd -q -19 -f -o "$w/www/archive/t/$B")
out=$(bash "$FETCH" --config "$w/pacman.conf" alpha beta 2>&1)
rm -rf -- "$w/db2"; cp -a -- "$w/db" "$w/db2"; mkdir -p "$w/root2"
if pacman --config "$w/pacman.conf" --root "$w/root2" --dbpath "$w/db2" -S --noconfirm beta >/dev/null 2>&1; then
    FAIL=$((FAIL + 1)); printf 'FAIL a changed package was installed\n%s\n' "$out"
else PASS=$((PASS + 1)); fi
cp -- "$w/beta.good" "$w/www/archive/t/$B"
mirror_state without-sig

# 6. The archive-only configuration: no CacheServer anywhere, the archive kept.
alt=$(bash "$FETCH" --config "$w/pacman.conf" --dry-run)
check "dry run: no CacheServer left" bash -c "! grep -q CacheServer <<<\"\$1\"" _ "$alt"
check "dry run: the archive is kept" grep -qF "Server = $H/archive/\$repo" <<<"$alt"
check "dry run: the include points at the copy" bash -c "grep -E '^Include = /' <<<\"\$1\" | grep -vqF '$w/list'" _ "$alt"
check "dry run: the rest of pacman.conf is unchanged" bash -c "grep -qx 'SigLevel = Required DatabaseOptional' <<<\"\$1\"" _ "$alt"
check "the original list is untouched" grep -q '^CacheServer' "$w/list"

# 7. Nothing to fall back from; arguments it must not take.
mv -- "$w/www/archive/t/$B" "$w/www/archive/t/$B.away"
fresh_cache
refuse "no package cache to leave out: says so" "names no package cache" \
    bash "$FETCH" --config "$w/pacman-nocache.conf" alpha beta
mv -- "$w/www/archive/t/$B.away" "$w/www/archive/t/$B"
refuse "refuses -Syu (syncing is the caller's step)" "do not pass" bash "$FETCH" --config "$w/pacman.conf" -Syu
refuse "refuses --noconfirm twice" "do not pass" bash "$FETCH" --config "$w/pacman.conf" --noconfirm alpha
refuse "refuses no targets" "no packages" bash "$FETCH" --config "$w/pacman.conf"
# shellcheck disable=SC2016  # $repo is pacman's
printf 'CacheServer = %s/mirror/$repo\n' "$H" >"$w/list-only-cache"
sed "s|Include = $w/list|Include = $w/list-only-cache|" "$w/pacman.conf" >"$w/pacman-onlycache.conf"
refuse "a list with only caches has no fallback" "no archive to fall back to" \
    bash "$FETCH" --config "$w/pacman-onlycache.conf" alpha

# 8. The snapshot list reached through a glob Include, from a file that
# includes it in turn: pass 2 still leaves out every cache.
mkdir -p "$w/lists.d"
printf '# the snapshot list\nInclude = %s/list\n' "$w" >"$w/lists.d/10-snapshot.list"
sed "s|Include = $w/list|Include = $w/lists.d/*.list|" "$w/pacman.conf" >"$w/pacman-glob.conf"
fresh_cache
expect_out "a glob Include of a file including the list: falls back to the archive" "archive only, after a package cache failed" \
    bash "$FETCH" --config "$w/pacman-glob.conf" alpha beta
check "and beta is the archive's file" cmp -- "$w/cache/$B" "$w/www/archive/t/$B"

printf 'pacman-fetch: %d pass, %d fail\n' "$PASS" "$FAIL"
((FAIL == 0))
