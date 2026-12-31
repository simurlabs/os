#!/usr/bin/env bash
# simurvan:lane arch
# packaging/mirror-sync.sh (ADR 0020) against a local stand-in for Forgejo
# (tests/fixtures/forgejo_releases_mock.py), copying from a file:// source
# laid out like the GitHub releases and signed with a throwaway key.
# Needs python3, curl, jq, gpg, tar; no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    fi
}
fails() { ! "$@"; }

export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
work=$(mktemp -d)
srv=''
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf -- "$work"' EXIT
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$work/fj"
python3 "$ROOT/tests/fixtures/forgejo_releases_mock.py" "$port" "$work/fj" &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null -H 'Authorization: token test-token' "http://127.0.0.1:$port/api/v1/repos/o/r" && break; sleep 0.1; done

export GNUPGHOME=$work/gnupg
mkdir -m700 "$GNUPGHOME"
gpg --batch --quiet --quick-gen-key --passphrase '' 'throwaway <test@simurvan.invalid>' ed25519 sign never 2>/dev/null
gpg --batch --armor --export >"$work/key.asc"
# The throwaway key stands in for the repository's (packaging/signature.sh).
SIG_TRUSTED_FPRS=$(gpg --batch --with-colons --list-keys | awk -F: '$1 == "fpr" { print $10; exit }')
export SIG_TRUSTED_FPRS

src=$work/src/testing
mkdir -p "$src"
sign() { rm -f "$1.sig"; gpg --batch --quiet --detach-sign -o "$1.sig" "$1"; }
# make_channel PKG...: package files (random bytes) and a database naming them.
make_channel() {
    local p f d=$work/db
    rm -rf "$d" "${src:?}"/*
    mkdir -p "$d"
    for p in "$@"; do
        f=$src/$p-x86_64.pkg.tar.zst
        head -c $((1000 + RANDOM)) /dev/urandom >"$f"
        sign "$f"
        mkdir -p "$d/$p"
        printf '%%FILENAME%%\n%s\n\n%%CSIZE%%\n%s\n\n%%SHA256SUM%%\n%s\n\n' \
            "$(basename "$f")" "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)" >"$d/$p/desc"
    done
    tar -czf "$src/simurvan.db" -C "$d" .
    cp "$src/simurvan.db" "$src/simurvan.files"
    sign "$src/simurvan.db"
    sign "$src/simurvan.files"
}
state() { jq -r --arg t "${1:-testing}" '.releases[] | select(.tag_name == $t) | [.assets[].name] | sort | join(" ")' "$work/fj/state.json"; }

export MIRROR_TOKEN=test-token SYNC_API=http://127.0.0.1:$port/api/v1 SYNC_REPO=o/r
export MIRROR_SOURCE_URL=file://$work/src MIRROR_DOWNLOAD_URL=http://127.0.0.1:$port/o/r/releases/download
export MIRROR_KEYFILE=$work/key.asc
sync() { bash "$ROOT/packaging/mirror-sync.sh" "$@"; }

make_channel tool-1.0-1 lib-2.0-1
# Releases switched off (the unit Codeberg starts some repositories without):
# refused with the setting to change, nothing written.
printf '{"next": 1, "empty": true, "files": [], "releases": [], "has_releases": false}' >"$work/fj/state.json"
out=$(sync testing 2>&1)
check "releases switched off are named" grep -q 'Enable repository releases' <<<"$out"
check "and nothing is written" bash -c "[[ \$(jq -r '.files | length' '$work/fj/state.json') == 0 ]]"
rm "$work/fj/state.json"
check "first copy into an empty repository" sync testing
check "a README was added so a release can be tagged" bash -c "[[ \$(jq -r '.files | join(\" \")' '$work/fj/state.json') == README.md ]]"
check "the channel release has exactly the source's files" bash -c "[[ '$(cd "$src" && find . -type f -printf "%f\\n" | sort | tr '\n' ' ' | sed 's/ $//')' == \"\$(jq -r '.releases[0] | [.assets[].name] | sort | join(\" \")' '$work/fj/state.json')\" ]]"
check "the mirror serves the same database bytes" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"
check "the mirror serves the same package bytes" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/tool-1.0-1-x86_64.pkg.tar.zst | cmp -s - '$src/tool-1.0-1-x86_64.pkg.tar.zst'"

out=$(sync testing 2>&1)
check "a second run uploads nothing" bash -c "! grep -q uploaded <<<'$out' && grep -q 'mirror in step (2 packages)' <<<'$out'"

# An upgrade: tool 1.1 replaces 1.0; the old file goes, lib stays.
make_channel tool-1.1-1
check "an upgrade is copied" sync testing
check "the old version is removed, the new one is there" bash -c "[[ \"\$(jq -r '.releases[0] | [.assets[].name] | sort | join(\" \")' '$work/fj/state.json')\" == 'simurvan.db simurvan.db.sig simurvan.files simurvan.files.sig tool-1.1-1-x86_64.pkg.tar.zst tool-1.1-1-x86_64.pkg.tar.zst.sig' ]]"

# A source database that does not match its signature: refused, nothing changes.
before=$(cat "$work/fj/state.json")
cp "$src/simurvan.db" "$work/good.db"
printf 'x' >>"$src/simurvan.db"
check "a database that fails its signature is refused" fails env MIRROR_TRIES=2 MIRROR_WAIT=0 bash "$ROOT/packaging/mirror-sync.sh" testing
check "and the mirror is untouched" bash -c "[[ \"\$(cat '$work/fj/state.json')\" == '$before' ]]"
cp "$work/good.db" "$src/simurvan.db"

# A package that does not match the database's SHA-256: refused before the
# database moves, so the mirror keeps serving the old, consistent channel.
make_channel tool-1.2-1
printf 'x' >>"$src/tool-1.2-1-x86_64.pkg.tar.zst"
check "a package that fails the database's SHA-256 is refused" fails sync testing
check "and the mirror's database is still the old one" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | tar -xzO --wildcards '*/desc' | grep -qx 'tool-1.1-1-x86_64.pkg.tar.zst'"

# An upload the mirror stores wrongly is caught by the final comparison.
make_channel tool-1.3-1
# (It replaces a database, so it goes up as staged.simurvan.db first: SH-8.)
echo "corrupt-upload staged.simurvan.db" >"$work/fj/faults"
check "a database the mirror stores wrongly fails the run" fails sync testing
check "the next run repairs it" sync testing
check "now the same bytes" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"

# A package file left short (an interrupted upload) is uploaded again.
python3 - "$work/fj/state.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
for a in s["releases"][0]["assets"]:
    if a["name"] == "tool-1.3-1-x86_64.pkg.tar.zst":
        a["size"] = 1
json.dump(s, open(sys.argv[1], "w"))
EOF
out=$(sync testing 2>&1)
check "a package of the wrong size is uploaded again" grep -q 'uploaded tool-1.3-1-x86_64.pkg.tar.zst' <<<"$out"

# A database that names a file the source no longer has (GitHub serving a
# cached database after a publish): tried again, then refused; the mirror's
# database does not move.
make_channel tool-1.4-1
rm "$src/tool-1.4-1-x86_64.pkg.tar.zst.sig"
out=$(MIRROR_TRIES=2 MIRROR_WAIT=0 bash "$ROOT/packaging/mirror-sync.sh" testing 2>&1)
check "a stale database is tried again" grep -q 'trying again in 0s (1 of 2)' <<<"$out"
check "then refused" grep -q 'still stale after 2 tries' <<<"$out"
check "and the mirror still serves the last good channel" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | tar -xzO --wildcards '*/desc' | grep -qx 'tool-1.3-1-x86_64.pkg.tar.zst'"
# The cache catches up while waiting: the second try copies it.
make_channel tool-1.5-1
mv "$src/tool-1.5-1-x86_64.pkg.tar.zst.sig" "$work/held.sig"
( sleep 2; mv "$work/held.sig" "$src/tool-1.5-1-x86_64.pkg.tar.zst.sig" ) &
mover=$!
check "a database that catches up is copied on a later try" env MIRROR_TRIES=5 MIRROR_WAIT=1 bash "$ROOT/packaging/mirror-sync.sh" testing
wait "$mover"
check "now the same bytes, again" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"

# A database missing for a moment (publish-github.sh deletes the old asset
# before it uploads the new one): tried again, copied once it is back.
make_channel tool-1.6-1
# Gone for longer than curl's own retries (1 + 2 + 4 s), as on GitHub.
mv "$src/simurvan.files" "$work/held.files"
( sleep 10; mv "$work/held.files" "$src/simurvan.files" ) &
mover=$!
out=$(MIRROR_TRIES=10 MIRROR_WAIT=2 bash "$ROOT/packaging/mirror-sync.sh" testing 2>&1)
rc=$?
wait "$mover"
check "a database missing mid-publish is tried again" grep -q 'simurvan.files (not served' <<<"$out"
check "and copied once it is back" test "$rc" -eq 0
check "with the whole channel" grep -q 'mirror in step (1 packages)' <<<"$out"
# One that stays missing still ends the run, after its tries.
make_channel tool-1.7-1
rm "$src/simurvan.db.sig"
check "a database that never comes is refused" fails env MIRROR_TRIES=2 MIRROR_WAIT=0 bash "$ROOT/packaging/mirror-sync.sh" testing
check "and the mirror keeps the last good channel" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | tar -xzO --wildcards '*/desc' | grep -qx 'tool-1.6-1-x86_64.pkg.tar.zst'"

# No cmp on PATH (archlinux:latest ships without diffutils, Promote run
# 47266827471): the copy and its final comparison still work.
make_channel tool-1.8-1
mkdir -p "$work/nocmp"
printf '#!/bin/sh\necho "cmp: command not found" >&2\nexit 127\n' >"$work/nocmp/cmp"
chmod +x "$work/nocmp/cmp"
out=$(PATH="$work/nocmp:$PATH" bash "$ROOT/packaging/mirror-sync.sh" testing 2>&1)
check "a host without cmp copies the channel" grep -q 'mirror in step (1 packages)' <<<"$out"
check "and never calls cmp" fails grep -q 'cmp: command not found' <<<"$out"
out=$(PATH="$work/nocmp:$PATH" bash "$ROOT/packaging/mirror-sync.sh" testing 2>&1)
check "and a second run there uploads nothing" fails grep -q uploaded <<<"$out"

# A database whose upload fails (audit SH-8): the new one goes up under a
# staging name first, so the mirror keeps serving the database it had
# (it used to be deleted first, leaving none until the next good run);
# the next run copies it and leaves no staging file.
cp "$src/simurvan.db" "$work/prev.db"
make_channel tool-1.9-1
# Every try fails (fj tries 3 times more).
for _ in 1 2 3 4; do printf '%s\n' "fail-upload simurvan.db" "fail-upload staged.simurvan.db"; done >"$work/fj/faults"
check "a database whose upload fails fails the run" fails sync testing
: >"$work/fj/faults"
check "the mirror still serves the database it had" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$work/prev.db'"
check "the next run copies the channel" sync testing
check "now the new database" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"
check "and no staging file is left" fails grep -q staged <<<"$(state testing)"

# A database and its signature move together (audit RX-CI-8): both go up
# staged before either replaces the old one, so a signature upload that
# fails leaves the old database beside its old signature, never the new
# database beside the old signature.
cp "$src/simurvan.db" "$work/prev.db"
make_channel tool-1.10-1
for _ in 1 2 3 4; do echo "fail-upload staged.simurvan.db.sig"; done >"$work/fj/faults"
check "a signature whose upload fails fails the run" fails sync testing
: >"$work/fj/faults"
check "and the database beside the old signature is still the old one" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$work/prev.db'"
check "the next run copies the pair" sync testing
check "now the new database and its signature" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db' && curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db.sig | cmp -s - '$src/simurvan.db.sig'"

# A package the mirror refuses as too large (413: Codeberg's size limit
# for one file, or the owner's quota) is left out, it and its signature,
# and the run goes on (ADR 0391): the rest of the channel and the
# database are copied, the run says which files the mirror lacks, and a
# client reads those from REPO_URL, its first Server. A database the
# mirror refuses still fails the run.
make_channel tool-1.10-1 big-9.0-1
for _ in 1 2 3 4; do printf '%s\n' "too-large big-9.0-1-x86_64.pkg.tar.zst"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "a package the mirror refuses as too large does not fail the run" test "$rc" = 0
check "the run names it, as a warning" grep -q '^::warning::.*big-9.0-1-x86_64.pkg.tar.zst' <<<"$out"
check "neither it nor its signature is on the mirror" fails grep -q 'big-9.0-1' <<<"$(state testing)"
check "the rest of the channel is" grep -q 'tool-1.10-1-x86_64.pkg.tar.zst tool-1.10-1-x86_64.pkg.tar.zst.sig' <<<"$(state testing)"
check "and the database is GitHub's" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"
check "the next run, with room, copies it" sync testing
check "now it is there" grep -q 'big-9.0-1-x86_64.pkg.tar.zst big-9.0-1-x86_64.pkg.tar.zst.sig' <<<"$(state testing)"
# A signature the mirror holds with other bytes is repaired (replaced,
# not left beside a staged copy).
make_channel tool-1.10-1 sigd-1.0-1
echo "corrupt-upload sigd-1.0-1-x86_64.pkg.tar.zst.sig" >"$work/fj/faults"
sync testing >/dev/null 2>&1
: >"$work/fj/faults"
check "a signature the mirror holds wrong is noticed (its size differs)" fails bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/sigd-1.0-1-x86_64.pkg.tar.zst.sig | cmp -s - '$src/sigd-1.0-1-x86_64.pkg.tar.zst.sig'"
check "the next run repairs it" sync testing
check "now the mirror serves the right signature" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/sigd-1.0-1-x86_64.pkg.tar.zst.sig | cmp -s - '$src/sigd-1.0-1-x86_64.pkg.tar.zst.sig'"
check "and no staging file is left" fails grep -q staged <<<"$(state testing)"
# A package the mirror holds wrong whose repair it refuses as too large:
# the wrong pair goes, so no client reads bytes that do not match.
make_channel tool-1.10-1 bad-1.0-1
echo "corrupt-upload bad-1.0-1-x86_64.pkg.tar.zst" >"$work/fj/faults"
sync testing >/dev/null 2>&1
for _ in 1 2 3 4; do echo "too-large staged.bad-1.0-1-x86_64.pkg.tar.zst"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "a refused repair does not fail the run" test "$rc" = 0
check "it is named" grep -q '^::warning::.*bad-1.0-1-x86_64.pkg.tar.zst' <<<"$out"
check "and the wrong file and its signature are gone from the mirror" fails grep -q 'bad-1.0-1' <<<"$(state testing)"
check "the next run, with room, copies it right" sync testing
check "now the right bytes" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/bad-1.0-1-x86_64.pkg.tar.zst | cmp -s - '$src/bad-1.0-1-x86_64.pkg.tar.zst'"

# A signature the mirror refuses (its quota is full: even a small file
# is refused): the file it signs goes too, never a file without it.
make_channel tool-1.10-1 lone-1.0-1
for _ in 1 2 3 4; do echo "too-large lone-1.0-1-x86_64.pkg.tar.zst.sig"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "a refused signature does not fail the run" test "$rc" = 0
check "its package is named as left out" grep -q '^::warning::.*lone-1.0-1-x86_64.pkg.tar.zst' <<<"$out"
check "and neither the package nor its signature is on the mirror" fails grep -q 'lone-1.0-1' <<<"$(state testing)"
check "the next run, with room, copies the pair" sync testing
check "now both" grep -q 'lone-1.0-1-x86_64.pkg.tar.zst lone-1.0-1-x86_64.pkg.tar.zst.sig' <<<"$(state testing)"
# Out of room for the database (ADR 0392): the mirror keeps its previous
# copy whole (database and every file it names), nothing staged is left
# holding room, and the run warns and goes on instead of failing.
cp "$src/simurvan.db" "$work/prev.db"
prevstate=$(state testing)
make_channel tool-1.12-1
for _ in 1 2 3 4; do printf '%s\n' "too-large staged.simurvan.db" "too-large simurvan.db"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "a mirror out of room for the database does not fail the run" test "$rc" = 0
check "it says the mirror keeps its previous copy" grep -q '^::warning::testing: the mirror is out of room' <<<"$out"
check "the mirror still serves its previous database" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$work/prev.db'"
now=$(state testing) kept=yes
for f in $prevstate; do
    [[ $f == simurvan.* || " $now " == *" $f "* ]] || kept=no
done
check "and every file that database names" test "$kept" = yes
check "nothing staged is left holding room" fails grep -q staged <<<"$(state testing)"
# Out of room for simurvan.files after simurvan.db went up: neither is
# swapped, so the mirror never serves this publish's database beside the
# last one's files list; a package this run added goes again.
curl -fsS -o "$work/prev.files" "http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.files"
make_channel tool-1.12-1 added-1.0-1
for _ in 1 2 3 4; do echo "too-large staged.simurvan.files"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "out of room for the files list: the run goes on" test "$rc" = 0
check "the database is still the previous one" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$work/prev.db'"
check "beside the previous files list" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.files | cmp -s - '$work/prev.files'"
check "the package this run added is gone again" fails grep -q 'added-1.0-1' <<<"$(state testing)"
check "and nothing staged is left" fails grep -q staged <<<"$(state testing)"
make_channel tool-1.12-1

# A channel's first copy out of room after simurvan.db went up: no
# database is left beside packages that are gone; the release is empty
# (clients read REPO_URL), and the next run with room copies it.
mkdir -p "$work/src/stable" && cp "$src"/* "$work/src/stable/"
for _ in 1 2 3 4; do echo "too-large simurvan.files"; done >"$work/fj/faults"
out=$(sync stable 2>&1)
rc=$?
: >"$work/fj/faults"
check "a first copy out of room: the run goes on" test "$rc" = 0
check "and the new channel holds nothing, not a database without its packages" test -z "$(state stable)"
check "the next run copies the new channel" sync stable
check "now its database" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/stable/simurvan.db | cmp -s - '$src/simurvan.db'"

# A signature of the database refused after the database itself was
# staged: the staged database goes too.
for _ in 1 2 3 4; do echo "too-large staged.simurvan.db.sig"; done >"$work/fj/faults"
out=$(sync testing 2>&1)
rc=$?
: >"$work/fj/faults"
check "out of room for the database's signature: the run goes on" test "$rc" = 0
check "and the staged database is gone again" fails grep -q staged <<<"$(state testing)"
check "the mirror still serves its previous database, beside its own signature" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$work/prev.db'"
check "with room, the next run brings it in step" sync testing
check "now the new database" bash -c "curl -fsS http://127.0.0.1:$port/o/r/releases/download/testing/simurvan.db | cmp -s - '$src/simurvan.db'"

# Run from a directory holding files named like its variables (audit
# SH-9: "rm -rf -- \"$d\" rel rid n s ..." removed them from $PWD).
mkdir -p "$work/cwd/n" && for f in rel rid s want name id b sum size f; do echo keep >"$work/cwd/$f"; done
make_channel tool-1.10-1
check "a run from a directory with such names" bash -c "cd '$work/cwd' && bash '$ROOT/packaging/mirror-sync.sh' testing"
check "leaves every one of them" bash -c "cd '$work/cwd' && [[ -d n ]] && for f in rel rid s want name id b sum size f; do [[ -f \$f ]] || exit 1; done"

# Names Forgejo or a client's URL would change (audit SH-19): an epoch's
# ":" or a "+" in a version. Refused before anything is uploaded.
before=$(state testing)
make_channel tool-1:2.0-1
out=$(sync testing 2>&1)
check "a package name with an epoch is refused" grep -q 'tool-1:2.0-1-x86_64.pkg.tar.zst: .*renames' <<<"$out"
make_channel tool-2.0+git1-1
out=$(sync testing 2>&1)
check "a package name with a + is refused" grep -q 'tool-2.0+git1-1-x86_64.pkg.tar.zst: .*renames' <<<"$out"
check "and nothing was uploaded" test "$(state testing)" = "$before"
make_channel tool-1.11-1
check "a channel with plain names is copied again" sync testing

check "channels the mirror does not carry are refused" fails sync candidates

# [simurvan-nonfree] (ADR 0043) is never copied: Codeberg takes free
# software only. A -nonfree channel is refused before anything is read,
# and a free channel whose database names a nonfree package (by name, or by
# a LicenseRef-* license) is refused before anything is uploaded.
before=$(cat "$work/fj/state.json")
for c in testing-nonfree stable-nonfree; do
    mkdir -p "$work/src/$c" && cp "$src"/* "$work/src/$c/"
    out=$(sync "$c" 2>&1)
    check "$c is refused" fails sync "$c"
    check "$c: and says why" grep -q 'never copied to a mirror' <<<"$out"
done
check "a -nonfree channel among others stops the run before anything" fails sync testing testing-nonfree
check "and nothing reached the mirror" bash -c "[[ \"\$(cat '$work/fj/state.json')\" == '$before' ]]"
# with_desc NAME LICENSE: the channel's database, with NAME and LICENSE added
# to its one package's desc, as repo-add writes them.
with_desc() {
    make_channel "$1-580.196.07-1"
    local d=$work/db/$1-580.196.07-1
    printf '%%NAME%%\n%s\n\n%%LICENSE%%\n%s\n\n' "$1" "$2" >>"$d/desc"
    tar -czf "$src/simurvan.db" -C "$work/db" .
    cp "$src/simurvan.db" "$src/simurvan.files"
    sign "$src/simurvan.db"
    sign "$src/simurvan.files"
}
with_desc nvidia-580xx GPL-2.0-only
out=$(sync testing 2>&1)
check "a database naming nvidia-580xx is refused" grep -q 'refusing to copy a channel with software that is not free: nvidia-580xx (one of NONFREE_PACKAGES)' <<<"$out"
check "and nothing was uploaded" bash -c "[[ \"\$(cat '$work/fj/state.json')\" == '$before' ]]"
with_desc some-driver LicenseRef-Vendor
out=$(sync testing 2>&1)
check "a LicenseRef-* license is refused" grep -q 'some-driver (license LicenseRef-Vendor)' <<<"$out"
check "and nothing was uploaded, again" bash -c "[[ \"\$(cat '$work/fj/state.json')\" == '$before' ]]"
with_desc some-tool MIT
check "a free package with a license is copied" sync testing
# Every workflow that runs mirror-sync.sh names its channels: none -nonfree.
for wf in "$ROOT"/.github/workflows/*.yml; do
    check "$(basename "$wf"): no -nonfree channel goes to mirror-sync.sh" fails grep -E '^[^#]*(mirror-sync\.sh[^#]*nonfree|for c in [^#]*nonfree)' "$wf"
done
check "a missing token is refused" fails env -u MIRROR_TOKEN bash "$ROOT/packaging/mirror-sync.sh" testing

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
