#!/usr/bin/env bash
# packaging/publish-github.sh against a local stand-in for GitHub's release
# API (tests/fixtures/github_releases_mock.py): a channel release it creates
# is never marked "latest" (GitHub would make every new channel the latest
# release of simurlabs/pkgs), and a release that already exists keeps the
# flag it has. Uses the candidates channel, whose path needs only gpg: the
# release is created the same way for every channel. Then a pacman channel
# (testing) built on its published database (audit SH-2): the database is
# the release's own asset, read through the API; a database that cannot be
# read (5xx), one that another publish replaced meanwhile, and a release
# with packages but no database each stop the publish before anything is
# uploaded or removed, and the normal path adds and keeps as before. A
# package must be what its .PKGINFO says and one the recipes build, and a
# keyring this checkout's (audit RV-CI-1). Needs python3, curl, jq, gpg,
# zstd, bsdtar, repo-add, vercmp; no root, nothing outside a temporary
# directory.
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

work=$(mktemp -d)
srv=''
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf -- "$work"' EXIT
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$work/gh"
python3 "$ROOT/tests/fixtures/github_releases_mock.py" "$port" "$work/gh" &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null -H 'Authorization: Bearer test-token' "http://127.0.0.1:$port/repos/o/r/releases" && break; sleep 0.1; done

export GNUPGHOME=$work/gnupg
mkdir -m700 "$GNUPGHOME"
gpg --batch --quiet --quick-gen-key --passphrase '' 'throwaway <test@simurvan.invalid>' ed25519 sign never 2>/dev/null
mkdir -p "$work/pkgs"
# The names the stand-in checkout's recipes build (check-packages.sh
# refuses any other): every package below.
mkdir -p "$work/recipes/all"
printf 'pkgname=(tool alpha beta gamma delta epsilon zeta eta theta iota kappa lambda lambda2 quickshell)\n' >"$work/recipes/all/PKGBUILD"
export PUBLISH_RECIPES=$work/recipes
mkpkg() { # mkpkg NAME [VERSION]: $work/pkgs/NAME-VERSION-x86_64.pkg.tar.zst (1.0-1), a .PKGINFO and one file
    local v=${2:-1.0-1}
    local d=$work/src-$1 f=$work/pkgs/$1-$v-x86_64.pkg.tar.zst
    rm -rf "$d" && mkdir -p "$d/usr/share/$1"
    printf 'pkgname = %s\npkgbase = %s\npkgver = %s\npkgdesc = test\narch = x86_64\nlicense = GPL-3.0-only\nsize = 6\n' "$1" "$1" "$v" >"$d/.PKGINFO"
    printf '%s\n' "$1" >"$d/usr/share/$1/file"
    tar -C "$d" -cf - .PKGINFO usr | zstd -q -f -o "$f"
    printf '%s' "$f"
}
p=$(mkpkg tool 1.0-1)
gpg --batch --quiet --detach-sign -o "$p.sig" "$p"

export GH_TOKEN=test-token PUBLISH_API=http://127.0.0.1:$port PUBLISH_UPLOADS=http://127.0.0.1:$port
# The releases' public download links, as GitHub serves them.
export PUBLISH_REPO_URL=http://127.0.0.1:$port/download
publish() { bash "$ROOT/packaging/publish-github.sh" "$@"; }

# The stand-in follows GitHub: a release created without make_latest is
# the latest one. publish-github.sh must say "false".
check "publish to a new channel release" publish candidates "$p"
check "one release, candidates" bash -c "[[ \$(jq '.releases | length' '$work/gh/state.json') == 1 && \$(jq -r '.releases[0].tag_name' '$work/gh/state.json') == candidates ]]"
check "created as not the latest" bash -c "[[ \$(jq -r '.releases[0].make_latest' '$work/gh/state.json') == false ]]"
check "the package and its signature are there" bash -c "[[ \$(jq -r '[.releases[0].assets[].name] | sort | join(\" \")' '$work/gh/state.json') == 'tool-1.0-1-x86_64.pkg.tar.zst tool-1.0-1-x86_64.pkg.tar.zst.sig' ]]"

# A release that exists keeps its flag, whatever it is: publishing never
# moves "latest" (an operator may have set it on purpose).
python3 - "$work/gh/state.json" <<'EOF'
import json, sys
s = json.load(open(sys.argv[1]))
s["releases"][0]["make_latest"] = "true"
json.dump(s, open(sys.argv[1], "w"))
EOF
q=$(mkpkg tool 1.1-1)
gpg --batch --quiet --detach-sign -o "$q.sig" "$q"
check "publish to the existing release" publish candidates "$q"
check "still one release" bash -c "[[ \$(jq '.releases | length' '$work/gh/state.json') == 1 ]]"
check "its flag is unchanged" bash -c "[[ \$(jq -r '.releases[0].make_latest' '$work/gh/state.json') == true ]]"
check "the new package was added" bash -c "[[ \$(jq '.releases[0].assets | length' '$work/gh/state.json') == 4 ]]"

# ------------------------------------------------- a pacman channel (SH-2)
KEY_FPR=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr:/ { print $10; exit }')
export KEY_FPR
st=$work/gh/state.json
names() { jq -r '.releases[] | select(.tag_name == "testing") | .assets[].name' "$st" | sort | tr '\n' ' '; }
db_digest() { jq -r '.releases[] | select(.tag_name == "testing") | .assets[] | select(.name == "simurvan.db") | .digest' "$st"; }
db_names() { # the packages the published testing database names
    curl -fsS -o "$work/check.db" "http://127.0.0.1:$port/download/testing/simurvan.db" &&
        tar -xzOf "$work/check.db" --wildcards '*/desc' | awk '/^%NAME%$/ { getline; print }' | sort | tr '\n' ' '
}
faults() { printf '%s\n' "$@" >>"$work/gh/faults"; }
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
absent() { ! grep -q -- "$1" <<<"$2"; }

A=$(mkpkg alpha) B=$(mkpkg beta) C=$(mkpkg gamma) D=$(mkpkg delta) E=$(mkpkg epsilon) F=$(mkpkg zeta) G=$(mkpkg eta)

# The normal path: a new channel, then a package added to its database.
check "testing: the first publish" publish testing "$A"
check "testing: a second package, built on the published database" publish testing "$B"
check "the database names both" test "$(db_names)" = "alpha beta "
check "and the release holds both, signed, with the databases" test "$(names)" = \
    "alpha-1.0-1-x86_64.pkg.tar.zst alpha-1.0-1-x86_64.pkg.tar.zst.sig beta-1.0-1-x86_64.pkg.tar.zst beta-1.0-1-x86_64.pkg.tar.zst.sig simurvan.db simurvan.db.sig simurvan.files simurvan.files.sig "

# The database answers 5xx however often it is tried: the publish stops,
# nothing is uploaded or removed (the database a failed download left out
# would have named only delta, and the clean-up removed alpha and beta).
before=$(names) dig=$(db_digest)
for _ in 1 2 3 4 5 6 7 8; do faults "fail-download simurvan.db"; done
refused "a database that cannot be downloaded stops the publish" 'cannot download simurvan\.db' publish testing "$D"
: >"$work/gh/faults"
check "nothing uploaded or removed" test "$(names)" = "$before"
check "the database is the one before" test "$(db_digest)" = "$dig"
check "it still names both" test "$(db_names)" = "alpha beta "

# One 5xx is tried again: the publish goes on as normal.
faults "fail-download simurvan.db"
check "a database that fails once is downloaded again" publish testing "$C"
check "and gamma joins alpha and beta" test "$(db_names)" = "alpha beta gamma "
: >"$work/gh/faults"

# Another publish replaces the database while this one builds (the
# packages-publish group's next job, or a download link still serving the
# previous one): this publish stops before uploading, so the other's
# epsilon stays in the database and in the release.
mkdir -p "$work/other"
curl -fsS -o "$work/other/simurvan.db.tar.gz" "http://127.0.0.1:$port/download/testing/simurvan.db"
curl -fsS -o "$work/other/simurvan.db.tar.gz.sig" "http://127.0.0.1:$port/download/testing/simurvan.db.sig"
bash "$ROOT/packaging/make-repo.sh" "$work/other" "$E" >/dev/null 2>&1
rid=$(jq -r '.releases[] | select(.tag_name == "testing") | .id' "$st")
for f in "$work/other/$(basename "$E")" "$work/other/$(basename "$E").sig"; do
    curl -fsS -o /dev/null -H 'Authorization: Bearer test-token' -H 'Content-Type: application/octet-stream' \
        --data-binary "@$f" "http://127.0.0.1:$port/repos/o/r/releases/$rid/assets?name=$(basename "$f")"
done
faults "swap-after-download simurvan.db $work/other/simurvan.db.tar.gz" \
    "swap-after-download simurvan.db.sig $work/other/simurvan.db.tar.gz.sig"
before=$(names)
refused "a database replaced during the build stops the publish" 'changed while this publish' publish testing "$F"
check "nothing uploaded or removed" test "$(names)" = "$before"
check "the other publish's database stands, epsilon in it" test "$(db_names)" = "alpha beta epsilon gamma "
check "zeta was not uploaded" absent zeta "$(names)"
: >"$work/gh/faults"

# Another publish replaces the database right after this one uploaded its
# own: this one removes nothing (theta stays, its own file named by the
# other database).
T=$(mkpkg theta) H=$(mkpkg iota)
rm -rf "$work/other" && mkdir -p "$work/other"
curl -fsS -o "$work/other/simurvan.db.tar.gz" "http://127.0.0.1:$port/download/testing/simurvan.db"
curl -fsS -o "$work/other/simurvan.db.tar.gz.sig" "http://127.0.0.1:$port/download/testing/simurvan.db.sig"
bash "$ROOT/packaging/make-repo.sh" "$work/other" "$T" >/dev/null 2>&1
for f in "$work/other/$(basename "$T")" "$work/other/$(basename "$T").sig"; do
    curl -fsS -o /dev/null -H 'Authorization: Bearer test-token' -H 'Content-Type: application/octet-stream' \
        --data-binary "@$f" "http://127.0.0.1:$port/repos/o/r/releases/$rid/assets?name=$(basename "$f")"
done
faults "swap-after-upload simurvan.db $work/other/simurvan.db.tar.gz" \
    "swap-after-upload simurvan.db.sig $work/other/simurvan.db.tar.gz.sig"
refused "a database replaced after this upload: no clean-up" 'removing nothing' publish testing "$H"
: >"$work/gh/faults"
check "theta, which only the other database names, is still there" grep -q theta-1.0-1-x86_64.pkg.tar.zst.sig <<<"$(names)"

# A release with packages but no database (a publish that stopped between
# deleting the old database and uploading the new one): never a database of
# only the new package, and never the clean-up.
jq '(.releases[] | select(.tag_name == "testing") | .assets) |= map(select(.name != "simurvan.db" and .name != "simurvan.db.sig"))' \
    "$st" >"$st.new" && mv "$st.new" "$st"
before=$(names)
refused "packages but no database stops the publish" 'no simurvan\.db' publish testing "$G"
check "nothing uploaded or removed" test "$(names)" = "$before"

# ------------------------------------ replacing a database (audit SH-8)
# A replaced asset goes up under a staging name first: an upload that
# fails leaves the channel serving the database it had (it used to be
# deleted first, leaving none, or a half upload, until the next publish),
# and the next publish goes through and leaves no staging file behind.
snames() { jq -r '.releases[] | select(.tag_name == "stable") | .assets[].name' "$st" | sort | tr '\n' ' '; }
sget() { curl -fsS -o "$2" "http://127.0.0.1:$port/download/stable/$1"; }
sdb_names() { sget simurvan.db "$work/s.db" && tar -xzOf "$work/s.db" --wildcards '*/desc' | awk '/^%NAME%$/ { getline; print }' | sort | tr '\n' ' '; }
check "stable: the first publish" publish stable "$A"
sget simurvan.db "$work/s-before.db"
# Each upload is tried 3 times (audit RX-CI-19): failing every try.
faults "fail-upload staged.simurvan.db" "fail-upload staged.simurvan.db" "fail-upload staged.simurvan.db"
refused "an upload of the database that fails stops the publish" 'error: 500' publish stable "$B"
: >"$work/gh/faults"
check "the channel still serves a database" sget simurvan.db "$work/s-after.db"
check "the one it had" cmp -s "$work/s-before.db" "$work/s-after.db"
check "and its signature" sget simurvan.db.sig "$work/s-after.db.sig"
check "which matches it" gpg --batch --verify "$work/s-after.db.sig" "$work/s-after.db"
check "the next publish goes through" publish stable "$B"
check "the database names both" test "$(sdb_names)" = "alpha beta "
check "no staging file is left" absent staged "$(snames)"

# ------------------------------------ a fault GitHub gets over (audit RX-CI-19)
# One upload cut off by a 500 leaves a half asset: it is deleted and the
# upload tried again, and the publish goes through.
faults "fail-upload staged.simurvan.db"
check "one failed upload of the database is tried again" publish stable "$C"
no_half() { ! jq -e '.releases[] | select(.tag_name == "stable") | .assets[] | select(.state != "uploaded" or (.name | startswith("staged.")))' "$st" >/dev/null; }
check "... and leaves no half asset or staging file" no_half
check "... and the new database names all three" test "$(sdb_names)" = "alpha beta gamma "
# A 502 on reading the release is read again; a 403 is no "no release":
# the publish stops and creates nothing.
nrel() { jq '[.releases[] | select(.tag_name == "stable")] | length' "$st"; }
faults "fail-release stable 502"
check "a 502 on the release is read again" publish stable "$C"
check "... and no second release is made" test "$(nrel)" = 1
faults "fail-release stable 403"
refused "a 403 on the release stops the publish" 'reading the stable release: HTTP 403' publish stable "$C"
check "... and creates no release" test "$(nrel)" = 1
: >"$work/gh/faults"
check "the signature matches the new database" bash -c "curl -fsS -o '$work/s.sig' 'http://127.0.0.1:$port/download/stable/simurvan.db.sig' && gpg --batch --verify '$work/s.sig' '$work/s.db'"

# ------------------------------- no step back a version (audit RX-CI-2)
# An older run's artifact published after a newer run ("Re-run failed
# jobs"): repo-add would replace the newer entry and the clean-up delete the
# newer file. Refused before anything is uploaded; ALLOW_DOWNGRADE=1 means it.
sversion() { sget simurvan.db "$work/v.db" && tar -xzOf "$work/v.db" --wildcards "$1-*/desc" | awk '/^%VERSION%$/ { getline; print }'; }
B11=$(mkpkg beta 1.1-1)
check "stable: beta 1.1-1" publish stable "$B11"
B10=$(mkpkg beta 1.0-1)
before=$(snames)
refused "an older beta is refused" 'beta 1\.0-1 is older than the published beta 1\.1-1' publish stable "$B10"
check "nothing uploaded or removed for it" test "$(snames)" = "$before"
check "the database still names beta 1.1-1" test "$(sversion beta)" = 1.1-1
check "ALLOW_DOWNGRADE=1 steps back on purpose" env ALLOW_DOWNGRADE=1 bash "$ROOT/packaging/publish-github.sh" stable "$B10"
check "now the database names beta 1.0-1" test "$(sversion beta)" = 1.0-1

# ------------------------- names GitHub would rename (audit SH-19)
# An epoch (":") or a "+" in a version: GitHub stores the file under
# another name than the database gives, so pacman gets a 404. Refused
# before anything is uploaded.
before=$(snames)
K=$(mkpkg kappa 1:1.0-1) L=$(mkpkg lambda 1.0+git1-1)
refused "a package name with an epoch is refused" "kappa-1:1.0-1-x86_64.pkg.tar.zst: .*renames" publish stable "$K"
refused "a package name with a + is refused" "lambda-1.0\+git1-1-x86_64.pkg.tar.zst: .*renames" publish stable "$L"
check "nothing uploaded" test "$(snames)" = "$before"

# ------------------------------------ a rebuild of a published version (audit RX-CI-1)
# Quickshell, Hyprland, Plymouth and greetd are never rebuilt the same
# bytes: a build that read a stale database and rebuilt one that is
# published keeps the published file. Any other package with other
# contents under a published name still stops the publish.
rebuilt() { # rebuilt NAME: NAME 1.0-1 again, with other contents
    mkpkg "$1" >/dev/null
    printf 'other bytes\n' >>"$work/src-$1/usr/share/$1/file"
    tar -C "$work/src-$1" -cf - .PKGINFO usr | zstd -q -f -o "$work/pkgs/$1-1.0-1-x86_64.pkg.tar.zst"
    printf '%s' "$work/pkgs/$1-1.0-1-x86_64.pkg.tar.zst"
}
qs=$(mkpkg quickshell)
check "stable: quickshell published" publish stable "$qs"
curl -fsS -o "$work/qs-before" "http://127.0.0.1:$port/download/stable/quickshell-1.0-1-x86_64.pkg.tar.zst"
check "a rebuilt quickshell already published is kept, not refused" publish stable "$(rebuilt quickshell)" "$(mkpkg kappa)"
curl -fsS -o "$work/qs-after" "http://127.0.0.1:$port/download/stable/quickshell-1.0-1-x86_64.pkg.tar.zst"
check "... the published file stays as it was" cmp -s "$work/qs-before" "$work/qs-after"
check "... and the other package of the publish goes through" grep -qw kappa <<<"$(sdb_names)"
refused "another package rebuilt with other contents still stops the publish" 'already published with other contents' publish stable "$(rebuilt alpha)"

# ------------------------------------ superseded files (audit RX-CI-7)
# A file the database stops naming stays until the next publish: the
# public link can serve the previous database, which names it, for minutes.
check "stable: alpha 2.0-1 replaces 1.0-1" publish stable "$(mkpkg alpha 2.0-1)"
check "... 1.0-1, which the previous database names, is still there" grep -qw alpha-1.0-1-x86_64.pkg.tar.zst <<<"$(snames)"
check "... and its signature" grep -qw alpha-1.0-1-x86_64.pkg.tar.zst.sig <<<"$(snames)"
check "stable: the next publish" publish stable "$(mkpkg lambda2)"
check "... removes 1.0-1, which neither of the last two databases names" absent alpha-1.0-1-x86_64.pkg.tar.zst "$(snames)"
check "... and 2.0-1 stays" grep -qw alpha-2.0-1-x86_64.pkg.tar.zst <<<"$(snames)"

# ------------------------------------ what a package is, from its .PKGINFO (audit RV-CI-1)
# repo-add names a database entry by the package's .PKGINFO, not its file
# name: a file whose name says something else, a name this checkout's
# recipes do not build, and a simurvan-keyring that is not this
# checkout's, whatever the file is called, are refused before anything is
# signed or uploaded, on every channel.
odd() { # odd FILE PKGNAME VERSION ARCH [LINE]: $work/odd/FILE whose .PKGINFO says PKGNAME VERSION ARCH, then LINE
    local d=$work/odd-src
    rm -rf "$d" && mkdir -p "$d" "$work/odd"
    printf 'pkgname = %s\npkgver = %s\narch = %s\nlicense = GPL-3.0-only\n' "$2" "$3" "$4" >"$d/.PKGINFO"
    [[ -z ${5:-} ]] || printf '%s\n' "$5" >>"$d/.PKGINFO"
    tar -C "$d" -cf - .PKGINFO | zstd -q -f -o "$work/odd/$1"
    printf '%s' "$work/odd/$1"
}
KRV=$(bash -c '. "$1"; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$ROOT/packaging/simurvan-keyring/PKGBUILD")
# The stand-in checkout builds a keyring too, so the last case reaches the keyring check.
mkdir -p "$work/recipes/keyring" && printf 'pkgname=simurvan-keyring\n' >"$work/recipes/keyring/PKGBUILD"
before=$(snames)
refused "a keyring under another file name is refused" 'its \.PKGINFO says simurvan-keyring 999-1 any' publish stable "$(odd zz-1-1-any.pkg.tar.zst simurvan-keyring 999-1 any)"
refused "a kernel headers file that is another package is refused" 'linux-t2-headers-7\.3\.6\.arch1-1-x86_64\.pkg\.tar\.zst: its \.PKGINFO says simurvan-keyring' publish stable "$(odd linux-t2-headers-7.3.6.arch1-1-x86_64.pkg.tar.zst simurvan-keyring 999-1 any)"
refused "another version under a package's name is refused" 'its \.PKGINFO says alpha 9\.0-1 x86_64' publish stable "$(odd alpha-3.0-1-x86_64.pkg.tar.zst alpha 9.0-1 x86_64)"
refused "a package no recipe builds is refused" 'stranger is not a package this checkout' publish stable "$(odd stranger-1-1-any.pkg.tar.zst stranger 1-1 any)"
refused "... on candidates too" 'stranger is not a package this checkout' publish candidates "$work/odd/stranger-1-1-any.pkg.tar.zst"
# repo-add reads `pkgname=simurvan-keyring` and `pkgname  =  simurvan-keyring`
# as pkgname, the last one winning: a line in any form but makepkg's is refused.
refused "a second pkgname written key=value is refused" "alpha-3\.0-1-x86_64\.pkg\.tar\.zst: its \.PKGINFO has a line repo-add would read otherwise: 5:pkgname=simurvan-keyring" publish stable "$(odd alpha-3.0-1-x86_64.pkg.tar.zst alpha 3.0-1 x86_64 pkgname=simurvan-keyring)"
refused "... and one with other spacing" "repo-add would read otherwise: 5:pkgname  =  simurvan-keyring" publish stable "$(odd alpha-3.1-1-x86_64.pkg.tar.zst alpha 3.1-1 x86_64 'pkgname  =  simurvan-keyring')"
refused "... and one indented" "repo-add would read otherwise: 5: pkgname = simurvan-keyring" publish stable "$(odd alpha-3.2-1-x86_64.pkg.tar.zst alpha 3.2-1 x86_64 ' pkgname = simurvan-keyring')"
refused "a keyring that is not this checkout's is refused under its own name" 'not this checkout' publish stable "$(odd "simurvan-keyring-$KRV-any.pkg.tar.zst" simurvan-keyring "$KRV" any)"
check "... and nothing was uploaded" test "$(snames)" = "$before"

printf 'publish-github: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
