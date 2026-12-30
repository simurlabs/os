#!/usr/bin/env bash
# simurvan:lane arch
# The rc and stable channels (ADR 0013, 0374), offline, with a throwaway key: the lock
# file (packaging/channel-lock.sh) and the exact repository it publishes
# (packaging/make-repo.sh with KEEP_SIGS). Needs Arch's pacman tools
# (repo-add, vercmp), bsdtar and gpg; touches nothing outside a temporary
# directory (CI: the archlinux container).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOCK=$ROOT/packaging/channel-lock.sh
PASS=0 FAIL=0
expect() { # expect <exit code> <name> <cmd...>
    local want=$1 name=$2 out got
    shift 2
    out=$("$@" 2>&1); got=$?
    if [[ $got == "$want" ]]; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s (exit %s, wanted %s)\n%s\n' "$name" "$got" "$want" "$(tail -n 5 <<<"$out")"
    fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GNUPGHOME=$work/gnupg
install -d -m700 "$GNUPGHOME"
gpg --batch --quick-gen-key --passphrase '' "promote test <test@simurvan.invalid>" ed25519 sign never 2>/dev/null
KEY_FPR=$(gpg --with-colons --list-keys test@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
export KEY_FPR
# The throwaway key stands in for the repository's (packaging/signature.sh).
export SIG_TRUSTED_FPRS=$KEY_FPR

mkpkg() { # mkpkg DIR NAME VERSION-REL: a minimal signed package
    local d=$1 n=$2 v=$3 s
    s=$(mktemp -d)
    printf 'pkgname = %s\npkgbase = %s\npkgver = %s\npkgdesc = test\nurl = x\nbuilddate = 1\npackager = test\nsize = 0\narch = any\n' "$n" "$n" "$v" >"$s/.PKGINFO"
    mkdir -p "$s/usr/share/$n" && echo "$v" >"$s/usr/share/$n/v"
    (cd "$s" && bsdtar --zstd -cf "$d/$n-$v-any.pkg.tar.zst" .PKGINFO usr)
    gpg --batch --yes --local-user "$KEY_FPR" --detach-sign --no-armor -o "$d/$n-$v-any.pkg.tar.zst.sig" "$d/$n-$v-any.pkg.tar.zst"
    rm -rf -- "$s"
}

# Testing's set at cut time.
c=$work/candidates
mkdir -p "$c"
mkpkg "$c" simurvan 0.0.1.r70.gabc-1
mkpkg "$c" simurvan-keyring 20261128-1
mkpkg "$c" simurvan-snapshot 2026.11.28-3
now=$(date -u -d 2026-11-29T07:00:00Z +%s)
"$LOCK" cut "$c" "$now" rc 0.0.1 >"$work/stable.lock"
expect 0 "a candidate may be served from its cut, no soak" grep -qx 'soak_until=2026-11-29T07:00:00Z' "$work/stable.lock"
expect 0 "it names its channel and version" bash -c "grep -qx channel=rc '$work/stable.lock' && [[ \$('$LOCK' version '$work/stable.lock') == 0.0.1 ]]"
expect 0 "one checksum line per package" test "$(grep -cE '^[0-9a-f]{64}  ' "$work/stable.lock")" = 3
expect 0 "in sha256sum's format" bash -c "cd '$c' && grep -E '^[0-9a-f]{64}  ' '$work/stable.lock' | sha256sum --quiet -c"
expect 0 "files lists the three" test "$("$LOCK" files "$work/stable.lock" | wc -l)" = 3

# verify: the locked files, unchanged, signed.
expect 0 "verify passes" "$LOCK" verify "$work/stable.lock" "$c"
cp -a "$c" "$work/t1"
printf x >>"$work/t1/simurvan-keyring-20261128-1-any.pkg.tar.zst"
expect 1 "a changed file is refused" "$LOCK" verify "$work/stable.lock" "$work/t1"
cp -a "$c" "$work/t2"
rm "$work/t2/simurvan-0.0.1.r70.gabc-1-any.pkg.tar.zst.sig"
expect 1 "a missing signature is refused" "$LOCK" verify "$work/stable.lock" "$work/t2"
cp -a "$c" "$work/t3"
cp "$work/t3/simurvan-keyring-20261128-1-any.pkg.tar.zst.sig" "$work/t3/simurvan-0.0.1.r70.gabc-1-any.pkg.tar.zst.sig"
expect 1 "another file's signature is refused" "$LOCK" verify "$work/stable.lock" "$work/t3"
rm "$work/t3/simurvan-keyring-20261128-1-any.pkg.tar.zst"
expect 1 "a missing file is refused" "$LOCK" verify "$work/stable.lock" "$work/t3"
cp "$work/stable.lock" "$work/hand.lock"
echo 'Server = https://example.invalid' >>"$work/hand.lock"
expect 1 "a line that is not an entry is refused" "$LOCK" verify "$work/hand.lock" "$c"
mkpkg "$c" simurvan 0.0.1.r71.gdef-1
"$LOCK" cut "$c" "$now" rc 0.0.1 >"$work/twice.lock"
expect 1 "one package locked twice is refused" "$LOCK" verify "$work/twice.lock" "$c"
rm "$c"/simurvan-0.0.1.r71.gdef-1-any.pkg.tar.zst*

# Forward only, against the stable lock it replaces.
o=$work/older
mkdir -p "$o"
mkpkg "$o" simurvan 0.0.1.r60.g111-1
mkpkg "$o" simurvan-keyring 20261128-1
mkpkg "$o" simurvan-snapshot 2026.11.20-1
"$LOCK" cut "$o" "$now" rc 0.0.1 >"$work/older.lock"
expect 0 "newer versions than stable pass" "$LOCK" verify "$work/stable.lock" "$c" "$work/older.lock"
expect 1 "going back is refused" "$LOCK" verify "$work/older.lock" "$o" "$work/stable.lock"
# A vercmp that cannot run (not installed, or failing) stops the check; it
# used to compare as "not older" and let the step back through (audit
# RX-CI-2, stable side).
install -d "$work/novercmp" && printf '#!/bin/sh\necho "vercmp: command not found" >&2\nexit 127\n' >"$work/novercmp/vercmp" && chmod +x "$work/novercmp/vercmp"
expect 1 "going back with no working vercmp is refused" env PATH="$work/novercmp:$PATH" "$LOCK" verify "$work/older.lock" "$o" "$work/stable.lock"
{ cat "$work/older.lock"; echo rollback=yes; } >"$work/revert.lock"
expect 0 "unless the lock says rollback=yes" "$LOCK" verify "$work/revert.lock" "$o" "$work/stable.lock"
grep -v simurvan-snapshot "$work/stable.lock" >"$work/fewer.lock"
expect 1 "dropping a package stable has is refused" "$LOCK" verify "$work/fewer.lock" "$c" "$work/stable.lock"

# The time gate: a candidate is due at its cut, a release at its release.
expect 1 "not due before its cut" "$LOCK" due "$work/stable.lock" $((now - 1))
expect 0 "due from its cut" "$LOCK" due "$work/stable.lock" "$now"

# The version it names holds the simurvan package to it (ADR 0374).
"$LOCK" cut "$c" "$now" rc 0.2.0-rc.1 >"$work/wrongver.lock"
expect 1 "a candidate whose simurvan is another version is refused" "$LOCK" verify "$work/wrongver.lock" "$c"
v=$work/v020
mkdir -p "$v"
mkpkg "$v" simurvan 0.2.0rc1.r90.gabc-1
mkpkg "$v" simurvan-keyring 20261128-1
"$LOCK" cut "$v" "$now" rc 0.2.0-rc.1 >"$work/rc1.lock"
expect 0 "0.2.0-rc.1 is simurvan 0.2.0rc1.rN" "$LOCK" verify "$work/rc1.lock" "$v"
expect 1 "a cut is never stable's" "$LOCK" cut "$v" "$now" stable 0.2.0
expect 1 "a cut names a version" "$LOCK" cut "$v" "$now" rc banana
expect 1 "0.2 is not a version" "$LOCK" cut "$v" "$now" rc 0.2

# Release: the stable lock is the candidate's files, unchanged.
"$LOCK" release "$work/rc1.lock" $((now + 3600)) >"$work/rel.lock"
expect 0 "the release names stable and the candidate's version" bash -c "grep -qx channel=stable '$work/rel.lock' && grep -qx version=0.2.0-rc.1 '$work/rel.lock'"
expect 0 "the release locks the same files" bash -c "diff <(grep -E '^[0-9a-f]{64}  ' '$work/rc1.lock') <(grep -E '^[0-9a-f]{64}  ' '$work/rel.lock')"
expect 0 "the release keeps the cut and is due when released" bash -c "[[ \$(sed -n 's/^cut=//p' '$work/rel.lock') == \$(sed -n 's/^cut=//p' '$work/rc1.lock') ]] && '$LOCK' due '$work/rel.lock' $((now + 3600)) && ! '$LOCK' due '$work/rel.lock' $((now + 3599))"
expect 0 "the release verifies against the candidate's files" "$LOCK" verify "$work/rel.lock" "$v"
expect 1 "a stable lock is not released again" "$LOCK" release "$work/rel.lock" "$now"

# The repository promotion publishes: exactly the locked files, with the
# signatures testing served.
r=$work/stable
mapfile -t files < <("$LOCK" files "$work/stable.lock")
KEEP_SIGS=1 "$ROOT/packaging/make-repo.sh" "$r" "${files[@]/#/$c/}" >/dev/null 2>&1
expect 0 "the database is signed" gpg --batch --verify "$r/simurvan.db.tar.gz.sig" "$r/simurvan.db.tar.gz"
for f in "${files[@]}"; do
    expect 0 "$f is the same file" cmp "$c/$f" "$r/$f"
    expect 0 "$f keeps its signature byte for byte" cmp "$c/$f.sig" "$r/$f.sig"
done
expect 0 "the database serves exactly the lock" "$LOCK" same "$work/stable.lock" "$r/simurvan.db.tar.gz"
expect 1 "and not the older lock" "$LOCK" same "$work/older.lock" "$r/simurvan.db.tar.gz"
KEEP_SIGS=1 "$ROOT/packaging/make-repo.sh" "$r" "$o/simurvan-0.0.1.r60.g111-1-any.pkg.tar.zst" >/dev/null 2>&1
expect 1 "a database that differs is noticed" "$LOCK" same "$work/stable.lock" "$r/simurvan.db.tar.gz"

# A published version is kept only when a rebuild installs the same thing.
mkpkgat() { # mkpkgat DIR BUILDDATE CONTENT: one version, built at another time
    local s
    s=$(mktemp -d)
    printf 'pkgname = k\npkgbase = k\npkgver = 1-1\npkgdesc = test\nurl = x\nbuilddate = %s\npackager = test\nsize = 0\narch = any\n' "$2" >"$s/.PKGINFO"
    mkdir -p "$s/usr/share/k" && echo "$3" >"$s/usr/share/k/v"
    mkdir -p "$1" && (cd "$s" && bsdtar --zstd -cf "$1/k-1-1-any.pkg.tar.zst" .PKGINFO usr)
    rm -rf -- "$s"
}
mkpkgat "$work/b1" 100 same
sleep 1
mkpkgat "$work/b2" 200 same
mkpkgat "$work/b3" 300 other
expect 1 "two builds are different bytes" cmp -s "$work/b1/k-1-1-any.pkg.tar.zst" "$work/b2/k-1-1-any.pkg.tar.zst"
expect 0 "but the same contents" bash -c "[[ \$('$LOCK' contents '$work/b1/k-1-1-any.pkg.tar.zst') == \$('$LOCK' contents '$work/b2/k-1-1-any.pkg.tar.zst') ]]"
expect 1 "a changed file is other contents" bash -c "[[ \$('$LOCK' contents '$work/b1/k-1-1-any.pkg.tar.zst') == \$('$LOCK' contents '$work/b3/k-1-1-any.pkg.tar.zst') ]]"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
