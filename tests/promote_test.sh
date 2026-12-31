#!/usr/bin/env bash
# simurvan:lane arch
# The channels (ADR 0013, 0374, 0383), offline, with a throwaway key: the lock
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
"$LOCK" cut "$c" "$now" stable 0.0.1 >"$work/stable.lock"
expect 0 "a release may be served from its cut, no soak" grep -qx 'soak_until=2026-11-29T07:00:00Z' "$work/stable.lock"
expect 0 "it names its channel and version" bash -c "grep -qx channel=stable '$work/stable.lock' && [[ \$('$LOCK' version '$work/stable.lock') == 0.0.1 ]]"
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
"$LOCK" cut "$c" "$now" stable 0.0.1 >"$work/twice.lock"
expect 1 "one package locked twice is refused" "$LOCK" verify "$work/twice.lock" "$c"
rm "$c"/simurvan-0.0.1.r71.gdef-1-any.pkg.tar.zst*

# Forward only, against the stable lock it replaces.
o=$work/older
mkdir -p "$o"
mkpkg "$o" simurvan 0.0.1.r60.g111-1
mkpkg "$o" simurvan-keyring 20261128-1
mkpkg "$o" simurvan-snapshot 2026.11.20-1
"$LOCK" cut "$o" "$now" stable 0.0.1 >"$work/older.lock"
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

# The time gate: a release is due at its cut.
expect 1 "not due before its cut" "$LOCK" due "$work/stable.lock" $((now - 1))
expect 0 "due from its cut" "$LOCK" due "$work/stable.lock" "$now"

# The version it names holds the simurvan package to it (ADR 0374), and a
# release is a final version (ADR 0383): rc served it first.
v=$work/v020
mkdir -p "$v"
mkpkg "$v" simurvan 0.2.0.r90.gabc-1
mkpkg "$v" simurvan-keyring 20261128-1
"$LOCK" cut "$v" "$now" stable 0.3.0 >"$work/wrongver.lock"
expect 1 "a release whose simurvan is another version is refused" "$LOCK" verify "$work/wrongver.lock" "$v"
"$LOCK" cut "$v" "$now" stable 0.2.0 >"$work/rel.lock"
expect 0 "0.2.0 is simurvan 0.2.0.rN" "$LOCK" verify "$work/rel.lock" "$v"
expect 1 "a release is never a candidate's version" "$LOCK" cut "$v" "$now" stable 0.2.0-rc.1
expect 1 "rc has no lock (ADR 0383)" "$LOCK" cut "$v" "$now" rc 0.2.0
expect 1 "a cut names a version" "$LOCK" cut "$v" "$now" stable banana
expect 1 "0.2 is not a version" "$LOCK" cut "$v" "$now" stable 0.2

# Which channel a green push feeds (ADR 0383).
expect 0 "main feeds Edge" bash -c "[[ \$('$LOCK' feed main 0.1.0-alpha.2) == testing ]]"
expect 0 "release/0.2 at 0.2.0-rc.1 feeds rc" bash -c "[[ \$('$LOCK' feed release/0.2 0.2.0-rc.1) == rc ]]"
expect 0 "release/0.2 at 0.2.0 feeds rc" bash -c "[[ \$('$LOCK' feed release/0.2 0.2.0) == rc ]]"
expect 0 "release/0.2 at 0.2.3 feeds rc" bash -c "[[ \$('$LOCK' feed release/0.2 0.2.3) == rc ]]"
expect 1 "release/0.2 building another line is refused" "$LOCK" feed release/0.2 0.3.0-rc.1
expect 1 "release/0.2 at 0.20.0 is another line" "$LOCK" feed release/0.2 0.20.0
expect 1 "a release branch at an alpha is refused" "$LOCK" feed release/0.2 0.2.0-alpha.1
expect 1 "release/0.2.1 is not a release branch" "$LOCK" feed release/0.2.1 0.2.1
expect 1 "release/next is not a release branch" "$LOCK" feed release/next 0.2.0
expect 1 "any other branch feeds nothing" "$LOCK" feed feat/x 0.2.0
expect 1 "a promote branch feeds nothing" "$LOCK" feed promote/release-0.2.0 0.2.0

# An older line never takes rc from a newer one (ADR 0383): a fix pushed to
# release/0.2 while rc serves 0.3 is skipped, not stepped back.
rcdb() { # rcdb DIR VERSION: a database serving simurvan VERSION
    mkdir -p "$1" && mkpkg "$1" simurvan "$2" && KEEP_SIGS=1 "$ROOT/packaging/make-repo.sh" "$1/r" "$1/simurvan-$2-any.pkg.tar.zst" >/dev/null 2>&1
}
rcdb "$work/rc3" 0.3.0rc1.r9.gabc-1
expect 0 "0.2.1 is behind rc's 0.3.0-rc.1" "$LOCK" behind "$work/rc3/r/simurvan.db.tar.gz" 0.2.1
expect 1 "0.3.0-rc.1 is not behind its own line" "$LOCK" behind "$work/rc3/r/simurvan.db.tar.gz" 0.3.0-rc.1
expect 1 "0.3.0-rc.2 is not behind" "$LOCK" behind "$work/rc3/r/simurvan.db.tar.gz" 0.3.0-rc.2
expect 1 "0.3.0 is not behind 0.3.0-rc.1" "$LOCK" behind "$work/rc3/r/simurvan.db.tar.gz" 0.3.0
rcdb "$work/rc4" 0.3.0.r12.gdef-1
expect 0 "0.3.0-rc.2 is behind a final 0.3.0" "$LOCK" behind "$work/rc4/r/simurvan.db.tar.gz" 0.3.0-rc.2
expect 1 "0.3.1-rc.1 is not behind 0.3.0" "$LOCK" behind "$work/rc4/r/simurvan.db.tar.gz" 0.3.1-rc.1
expect 1 "an empty channel holds nothing back" "$LOCK" behind "$work/none.db" 0.2.0
expect 1 "going behind with no working vercmp is refused" env PATH="$work/novercmp:$PATH" "$LOCK" behind "$work/rc3/r/simurvan.db.tar.gz" 0.2.1

# An ISO E2E run whose commit a later published one supersedes stops,
# saying why (ADR 0385): the update would install that later simurvan over
# the one under test.
rcdb "$work/sup" 0.1.0alpha2.r2790.g27455bf4-1
expect 0 "commit 2788 is superseded by testing's 2790" "$LOCK" superseded "$work/sup/r/simurvan.db.tar.gz" 2788
expect 1 "the commit testing serves is not" "$LOCK" superseded "$work/sup/r/simurvan.db.tar.gz" 2790
expect 1 "nor a newer one (testing not yet published)" "$LOCK" superseded "$work/sup/r/simurvan.db.tar.gz" 2791
expect 1 "an empty channel supersedes nothing" "$LOCK" superseded "$work/none.db" 1
expect 1 "COUNT is a number" "$LOCK" superseded "$work/sup/r/simurvan.db.tar.gz" r2788
expect 0 "ISO E2E runs for every main push, cancels the run before it, and stops a superseded run before its test" python3 - "$ROOT/.github/workflows/iso-e2e.yml" <<'PY'
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
on = w.get(True, w.get("on"))
assert on["push"] == {"branches": ["main"]}, on["push"]
c = w["concurrency"]
assert "github.event_name == 'push' && github.ref == 'refs/heads/main'" in c["cancel-in-progress"], c
assert "workflow_dispatch" in c["group"] and "github.run_id" in c["group"], c
for j in ("install", "migrate"):
    steps = w["jobs"][j]["steps"]
    names = [s.get("name") for s in steps]
    n, r = names.index("Is this commit still the newest in testing"), names.index("Run the test")
    assert n < r, (j, names)
    run = steps[n]["run"]
    assert "channel-lock.sh superseded" in run and "exit 1" in run and "superseded=true" not in run, j
    assert steps[n]["if"] == "github.event_name == 'push'" and "if" not in steps[r], j
PY

# rc takes testing's bytes for every version this checkout builds (ADR
# 0383): one name and version is one file on every channel.
rec=$work/recipes
mkdir -p "$rec/k" "$rec/simurvan" "$rec/old"
printf 'pkgname=(k k-headers)\npkgver=1\npkgrel=1\n' >"$rec/k/PKGBUILD"
printf 'pkgname=simurvan\npkgver=0\npkgrel=1\npkgver() { echo 0.2.0rc1.r9.gabc; }\n' >"$rec/simurvan/PKGBUILD"
printf 'pkgname=old\npkgver=3\npkgrel=1\n' >"$rec/old/PKGBUILD"
e=$work/edge
mkdir -p "$e"
mkpkg "$e" k 1-1
mkpkg "$e" k-headers 1-1
mkpkg "$e" old 2-1
mkpkg "$e" stranger 1-1
mkpkg "$e" simurvan 0.1.0alpha2.r5.gdef-1
KEEP_SIGS=1 "$ROOT/packaging/make-repo.sh" "$e/repo" "$e"/*.pkg.tar.zst >/dev/null 2>&1
srv=$work/srv/testing
mkdir -p "$srv"
cp "$e"/*.pkg.tar.zst "$e"/*.pkg.tar.zst.sig "$srv/"
cp "$e/repo/simurvan.db.tar.gz" "$srv/simurvan.db"
cp "$e/repo/simurvan.db.tar.gz.sig" "$srv/simurvan.db.sig"
expect 0 "reuse names the versions this checkout builds, and only those" bash -c "[[ \$('$LOCK' reuse '$srv/simurvan.db' '$rec' | tr '\n' ' ') == 'k-1-1-any.pkg.tar.zst k-headers-1-1-any.pkg.tar.zst ' ]]"
expect 0 "an empty channel has nothing to reuse" bash -c "[[ -z \$('$LOCK' reuse '$work/none.db' '$rec') ]]"
# The pinned recipes repository's recipes a channel lacks (ADR 0388):
# built, the rest served as they are; one packaging/ builds is its alone.
pr=$work/pkgsrec own=$work/ownrec
mkdir -p "$pr/have" "$pr/newer" "$pr/older" "$pr/split" "$pr/mine" "$own/mine"
printf 'pkgname=old\npkgver=1\npkgrel=1\n' >"$pr/older/PKGBUILD"
printf 'pkgname=(k k-headers)\npkgver=1\npkgrel=1\n' >"$pr/have/PKGBUILD"
printf 'pkgname=old\npkgver=3\npkgrel=1\n' >"$pr/newer/PKGBUILD"
printf 'pkgname=(k k-new)\npkgver=1\npkgrel=1\n' >"$pr/split/PKGBUILD"
printf 'pkgname=stranger\npkgver=2\npkgrel=1\n' >"$pr/mine/PKGBUILD"
printf 'pkgname=stranger\npkgver=2\npkgrel=1\n' >"$own/mine/PKGBUILD"
expect 0 "lacks names a newer recipe and a split package the channel lacks, not one it serves, not an older one (a later pin went first), not one packaging/ builds" bash -c "[[ \$('$LOCK' lacks '$srv/simurvan.db' '$pr' '$own' | tr '\n' ' ') == 'newer split ' ]]"
expect 0 "an empty channel lacks every recipe" bash -c "[[ \$('$LOCK' lacks '$work/none.db' '$pr' | tr '\n' ' ') == 'have mine newer older split ' ]]"
mkdir -p "$work/badrec/x" && printf 'pkgver=1\n' >"$work/badrec/x/PKGBUILD"
expect 1 "a recipe that names no package stops it" "$LOCK" lacks "$srv/simurvan.db" "$work/badrec"
expect 1 "no recipes folder stops it" "$LOCK" lacks "$srv/simurvan.db" "$work/nowhere"
expect 0 "repo.conf pins the recipes repository to one full commit" bash -c ". '$ROOT/packaging/repo.conf'; [[ \$PKGS_COMMIT =~ ^[0-9a-f]{40}\$ ]]"
expect 0 "lacks reads relative folders from where it is run" bash -c "cd '$work' && [[ \$('$LOCK' lacks '$srv/simurvan.db' pkgsrec ownrec | tr '\n' ' ') == 'newer split ' ]]"
# What the channel no longer lacks once the publish holds its lock is left
# out of what it signs (ADR 0388).
kept=$work/kept
mkdir -p "$kept"
mkpkg "$kept" old 3-1
mkpkg "$kept" k-new 1-1
expect 0 "keep leaves only the packages of the recipes still lacking" bash -c "printf 'newer\n' | '$LOCK' keep '$kept' '$pr' && [[ \$(cd '$kept' && ls *.pkg.tar.zst | tr '\n' ' ') == 'old-3-1-any.pkg.tar.zst ' ]]"
expect 1 "keep refuses a folder that is no recipe" bash -c "printf '../x\n' | '$LOCK' keep '$kept' '$pr'"
# The pinned recipes, at exactly the pin (packaging/pkgs-recipes.sh).
up=$work/pkgs-up
git init -q "$up" && mkdir -p "$up/pkgbuilds/a" && printf 'pkgname=a\npkgver=1\npkgrel=1\n' >"$up/pkgbuilds/a/PKGBUILD"
git -C "$up" add -A && git -C "$up" -c user.name=t -c user.email=t@t commit -qm one
pin=$(git -C "$up" rev-parse HEAD)
git -C "$up" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
pk=$work/pk && mkdir -p "$pk" && cp "$ROOT/packaging/pkgs-recipes.sh" "$pk/"
sed "s/^PKGS_COMMIT=.*/PKGS_COMMIT=$pin/" "$ROOT/packaging/repo.conf" >"$pk/repo.conf"
expect 0 "pkgs-recipes checks out the pin, not the branch's newest, and prints its pkgbuilds" bash -c "cd '$work' && d=\$(PKGS_GIT_URL='file://$up' bash '$pk/pkgs-recipes.sh' clone1) && [[ \$d == '$work/clone1/pkgbuilds' && \$(git -C clone1 rev-parse HEAD) == '$pin' ]]"
sed "s/^PKGS_COMMIT=.*/PKGS_COMMIT=abc/" "$ROOT/packaging/repo.conf" >"$pk/repo.conf"
expect 1 "... and refuses a pin that is not a full commit" env PKGS_GIT_URL="file://$up" bash "$pk/pkgs-recipes.sh" "$work/clone2"
sed "s/^PKGS_COMMIT=.*/PKGS_COMMIT=$(printf '%040d' 0)/" "$ROOT/packaging/repo.conf" >"$pk/repo.conf"
expect 1 "... or one the recipes repository does not have" env PKGS_GIT_URL="file://$up" bash "$pk/pkgs-recipes.sh" "$work/clone3"
built=$work/built
mkdir -p "$built"
mkpkg "$built" k 1-1
mkpkg "$built" simurvan 0.2.0rc1.r9.gabc-1
rm -f "$built"/*.sig
"$LOCK" reuse "$srv/simurvan.db" "$rec" >"$work/reuse.list"
expect 0 "take downloads the files the build chose, with their signatures" env TAKE_URL="file://$work/srv" "$LOCK" take testing "$work/taken" "$built" "$work/reuse.list"
expect 0 "... the same bytes testing serves" cmp "$e/k-1-1-any.pkg.tar.zst" "$work/taken/k-1-1-any.pkg.tar.zst"
expect 0 "... and their signatures" cmp "$e/k-headers-1-1-any.pkg.tar.zst.sig" "$work/taken/k-headers-1-1-any.pkg.tar.zst.sig"
expect 0 "... and this run's build of the same package is dropped" bash -c "[[ ! -e '$built/k-1-1-any.pkg.tar.zst' && -e '$built/simurvan-0.2.0rc1.r9.gabc-1-any.pkg.tar.zst' ]]"
printf x >>"$srv/k-1-1-any.pkg.tar.zst"
expect 1 "a taken file that does not match its signature is refused" env TAKE_URL="file://$work/srv" "$LOCK" take testing "$work/taken2" "$built" "$work/reuse.list"
cp "$e/k-1-1-any.pkg.tar.zst" "$srv/"
# testing moved on between the build and the publish: the file the build
# skipped is gone, and the publish stops rather than go without it.
mv "$srv/k-headers-1-1-any.pkg.tar.zst" "$work/k-headers.moved"
expect 1 "a chosen file testing no longer has stops the publish" env TAKE_URL="file://$work/srv" "$LOCK" take testing "$work/taken3" "$built" "$work/reuse.list"
mv "$work/k-headers.moved" "$srv/k-headers-1-1-any.pkg.tar.zst"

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
