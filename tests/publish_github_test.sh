#!/usr/bin/env bash
# simurvan:lane arch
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
# The throwaway key stands in for the repository's (packaging/signature.sh).
SIG_TRUSTED_FPRS=$(gpg --batch --with-colons --list-secret-keys | awk -F: '/^fpr:/ { print $10; exit }')
export SIG_TRUSTED_FPRS
mkdir -p "$work/pkgs"
# The names the stand-in checkout's recipes build (check-packages.sh
# refuses any other): every package below.
mkdir -p "$work/recipes/all"
printf 'pkgname=(tool alpha beta gamma delta epsilon zeta eta theta iota kappa lambda lambda2 quickshell simurvan)\n' >"$work/recipes/all/PKGBUILD"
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

# Two runs for one commit (ADR 0307): the second's [simurvan] is other
# bytes under the same name. Told the commit, the publish reads it in the
# database it just read through the API and ends well with nothing
# uploaded; not told, the strict contents check still refuses it.
S1=$(mkpkg simurvan 0.1.0.r5.gabcdef12-1)
check "testing: [simurvan] of commit abcdef12 published" env PUBLISH_COMMIT=abcdef1234567890abcdef1234567890abcdef12 bash "$ROOT/packaging/publish-github.sh" testing "$S1"
before=$(names) dig=$(db_digest)
printf 'rebuilt\n' >"$work/src-simurvan/usr/share/simurvan/again"
tar -C "$work/src-simurvan" -cf - .PKGINFO usr | zstd -q -f -o "$S1"
refused "the same commit rebuilt, not told the commit, is refused as before" 'already published with other contents' publish testing "$S1"
check "the same commit rebuilt, told the commit, ends well" env PUBLISH_COMMIT=abcdef1234567890abcdef1234567890abcdef12 bash "$ROOT/packaging/publish-github.sh" testing "$S1"
check "... and uploads nothing" test "$(names)" = "$before"
check "... and leaves the database as it was" test "$(db_digest)" = "$dig"
check "another commit is published as ever" env PUBLISH_COMMIT=0123456789abcdef0123456789abcdef01234567 bash "$ROOT/packaging/publish-github.sh" testing "$(mkpkg alpha 1.1-1)"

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
# A package of the pinned recipes repository (ADR 0388): allowed only when
# the publish names those recipes, and never into a -nonfree channel.
mkdir -p "$work/pkgsrec/brave-browser"
printf 'pkgname=brave-browser\npkgver=1\npkgrel=1\n' >"$work/pkgsrec/brave-browser/PKGBUILD"
bp=$(odd brave-browser-1-1-x86_64.pkg.tar.zst brave-browser 1-1 x86_64)
refused "a recipes-repository package without the pinned recipes is refused" 'brave-browser is not a package this checkout' bash "$ROOT/packaging/check-packages.sh" testing "$bp"
check "... allowed with them (PKGS_RECIPES)" env PKGS_RECIPES="$work/pkgsrec" bash "$ROOT/packaging/check-packages.sh" testing "$bp"
refused "... with a stranger still refused" 'stranger is not a package' env PKGS_RECIPES="$work/pkgsrec" bash "$ROOT/packaging/check-packages.sh" rc "$bp" "$work/odd/stranger-1-1-any.pkg.tar.zst"
refused "... and never into a -nonfree channel" 'brave-browser is not a package of NONFREE_PACKAGES' env PKGS_RECIPES="$work/pkgsrec" bash "$ROOT/packaging/check-packages.sh" testing-nonfree "$bp"
# repo-add reads `pkgname=simurvan-keyring` and `pkgname  =  simurvan-keyring`
# as pkgname, the last one winning: a line in any form but makepkg's is refused.
refused "a second pkgname written key=value is refused" "alpha-3\.0-1-x86_64\.pkg\.tar\.zst: its \.PKGINFO has a line repo-add would read otherwise: 5:pkgname=simurvan-keyring" publish stable "$(odd alpha-3.0-1-x86_64.pkg.tar.zst alpha 3.0-1 x86_64 pkgname=simurvan-keyring)"
refused "... and one with other spacing" "repo-add would read otherwise: 5:pkgname  =  simurvan-keyring" publish stable "$(odd alpha-3.1-1-x86_64.pkg.tar.zst alpha 3.1-1 x86_64 'pkgname  =  simurvan-keyring')"
refused "... and one indented" "repo-add would read otherwise: 5: pkgname = simurvan-keyring" publish stable "$(odd alpha-3.2-1-x86_64.pkg.tar.zst alpha 3.2-1 x86_64 ' pkgname = simurvan-keyring')"
reserved=$(odd alpha-3.3-1-x86_64.pkg.tar.zst alpha 3.3-1 x86_64 '_depends = inert')
refused "internal metadata is refused by the publisher" 'unsupported field: 5:_depends' publish testing "$reserved"
refused "direct repository builds refuse internal metadata" 'unsupported field: 5:_depends' \
    env KEY_FPR="$SIG_TRUSTED_FPRS" bash "$ROOT/packaging/make-repo.sh" "$work/refused-repo" "$reserved"
check "the refused package was not signed" test ! -e "$work/refused-repo/${reserved##*/}.sig"
# A second member could make archive readers disagree about the package.
duplicate="$work/odd/alpha-3.4-1-x86_64.pkg.tar.zst"
printf 'pkgname = alpha\npkgver = 3.4-1\narch = x86_64\n' >"$work/odd-src/.PKGINFO"
tar -C "$work/odd-src" -cf - .PKGINFO .PKGINFO | zstd -q -f -o "$duplicate"
refused "a second metadata member is refused" 'expected exactly one \.PKGINFO' publish testing "$duplicate"
refused "a keyring that is not this checkout's is refused under its own name" 'not this checkout' publish stable "$(odd "simurvan-keyring-$KRV-any.pkg.tar.zst" simurvan-keyring "$KRV" any)"
check "... and nothing was uploaded" test "$(snames)" = "$before"

# ------------------- signatures by an expired or revoked key (audit RV-CI-6)
# gpg exits 0 for them; publish-github.sh (candidates' files, the
# published database) and make-repo.sh (a kept signature) hold each one to
# packaging/signature.sh's rule and refuse them.
XG=$work/xg
install -d -m700 "$XG" "$XG-r"
GNUPGHOME=$XG gpg --batch --quiet --faked-system-time 20200101T000000 --passphrase '' --quick-gen-key 'Expired <x@test.invalid>' ed25519 sign 1d 2>/dev/null
XFPR=$(GNUPGHOME=$XG gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
GNUPGHOME=$XG-r gpg --batch --quiet --passphrase '' --quick-gen-key 'Revoked <r@test.invalid>' ed25519 sign never 2>/dev/null
RFPR=$(GNUPGHOME=$XG-r gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
xp=$(mkpkg tool 7.0-1)
GNUPGHOME=$XG gpg --batch --quiet --yes --faked-system-time 20200101T120000 --detach-sign -o "$xp.sig" "$xp" 2>/dev/null
rp=$(mkpkg alpha 7.0-1)
GNUPGHOME=$XG-r gpg --batch --quiet --yes --detach-sign -o "$rp.sig" "$rp" 2>/dev/null
sed 's/^:-----/-----/' "$XG-r/openpgp-revocs.d/$RFPR.rev" | GNUPGHOME=$XG-r gpg --batch --quiet --import 2>/dev/null
for h in "$XG" "$XG-r"; do GNUPGHOME=$h gpg --batch --armor --export 2>/dev/null | gpg --batch --quiet --import 2>/dev/null; done
check "gpg itself exits 0 for both" bash -c "gpg --batch --verify '$xp.sig' '$xp' 2>/dev/null && gpg --batch --verify '$rp.sig' '$rp' 2>/dev/null"
before=$(jq -r '.releases[] | select(.tag_name == "candidates") | .assets[].name' "$st" | sort)
refused "candidates: a package signed by a key that has expired is refused" 'tool-7\.0-1-x86_64\.pkg\.tar\.zst: no valid signature next to it: a signature by a key that has expired \(EXPKEYSIG\)' \
    env SIG_TRUSTED_FPRS="$SIG_TRUSTED_FPRS $XFPR" bash "$ROOT/packaging/publish-github.sh" candidates "$xp"
refused "candidates: ... and one signed by a key that is revoked" 'no valid signature next to it: a signature by a key that is revoked \(REVKEYSIG\)' \
    env SIG_TRUSTED_FPRS="$SIG_TRUSTED_FPRS $RFPR" bash "$ROOT/packaging/publish-github.sh" candidates "$rp"
check "... nothing was uploaded" test "$(jq -r '.releases[] | select(.tag_name == "candidates") | .assets[].name' "$st" | sort)" = "$before"
refused "a kept signature by a revoked key is refused (make-repo.sh)" 'signature check failed for .*alpha-7\.0-1-x86_64\.pkg\.tar\.zst: a signature by a key that is revoked' \
    env KEEP_SIGS=1 SIG_TRUSTED_FPRS="$SIG_TRUSTED_FPRS $RFPR" bash "$ROOT/packaging/publish-github.sh" testing-aarch64 "$rp"
# A published database whose signature is by the revoked key.
cp -- "$rp" "$work/fake.db" && cp -- "$rp.sig" "$work/fake.db.sig"
rid=$(jq -r '.releases[] | select(.tag_name == "testing") | .id' "$st")
for n in simurvan.db simurvan.db.sig; do
    id=$(jq -r --arg n "$n" '.releases[] | select(.tag_name == "testing") | .assets[] | select(.name == $n) | .id' "$st")
    [[ -z $id ]] || curl -fsS -o /dev/null -X DELETE -H 'Authorization: Bearer test-token' "http://127.0.0.1:$port/repos/o/r/releases/assets/$id"
done
curl -fsS -o /dev/null -H 'Authorization: Bearer test-token' -H 'Content-Type: application/octet-stream' --data-binary "@$work/fake.db" "http://127.0.0.1:$port/repos/o/r/releases/$rid/assets?name=simurvan.db"
curl -fsS -o /dev/null -H 'Authorization: Bearer test-token' -H 'Content-Type: application/octet-stream' --data-binary "@$work/fake.db.sig" "http://127.0.0.1:$port/repos/o/r/releases/$rid/assets?name=simurvan.db.sig"
refused "a published database signed by a revoked key is not built on" 'the published testing database does not match its signature \(a signature by a key that is revoked \(REVKEYSIG\)\)' \
    env SIG_TRUSTED_FPRS="$SIG_TRUSTED_FPRS $RFPR" bash "$ROOT/packaging/publish-github.sh" testing "$(mkpkg eta 2.0-1)"

# ------------------- the keyrings machines hold must take it (ADR 0145)
# What a publish signs is held to the simurvan-keyring the channel serves
# now and to the one the new database names, as pacman on a machine with
# only that keyring would hold it (packaging/keyring-accepts.sh). Test
# keys: OLD, a primary that signs (the old repository key); NEW, a
# certify-only primary with the signing subkey S1, and later S2. Two
# keyrings that hold only S1's secret (phase 1) and only S2's (phase 2),
# as CI holds one exported subkey.
KG=$work/kg
install -d -m700 "$KG" "$work/k1" "$work/k2"
kg() { GNUPGHOME=$KG gpg --batch --quiet "$@" 2>/dev/null; }
kg --passphrase '' --quick-gen-key 'Old <old@test.invalid>' ed25519 sign never
OLDK=$(kg --with-colons --list-keys old@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
kg --passphrase '' --quick-gen-key 'New <new@test.invalid>' ed25519 cert never
NEWK=$(kg --with-colons --list-keys new@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
kg --passphrase '' --quick-add-key "$NEWK" ed25519 sign never
subs() { kg --with-colons --list-keys "$NEWK" | awk -F: '$1 == "sub" { s = 1; next } s && $1 == "fpr" { print $10; s = 0 }'; }
S1=$(subs | sed -n 1p)
kg --armor --export "$OLDK" "$NEWK" >"$work/pub-s1.asc"
# Phase 1's CI keyring: S1's secret, the old key's secret (it signed the
# transition keyring), every public key.
kg --armor --export-secret-subkeys "$S1!" | GNUPGHOME=$work/k1 gpg --batch --quiet --import 2>/dev/null
kg --armor --export-secret-keys "$OLDK" | GNUPGHOME=$work/k1 gpg --batch --quiet --import 2>/dev/null
sleep 1 # S2 is newer than S1: gpg signs with the newest usable subkey
kg --passphrase '' --quick-add-key "$NEWK" ed25519 sign never
S2=$(subs | sed -n 2p)
kg --armor --export "$OLDK" "$NEWK" >"$work/pub-s2.asc"
kg --armor --export-secret-subkeys "$S2!" | GNUPGHOME=$work/k2 gpg --batch --quiet --import 2>/dev/null
for h in k1 k2; do GNUPGHOME=$work/$h gpg --batch --quiet --import "$work/pub-s2.asc" 2>/dev/null; done
check "the test keys were made (OLD, NEW with S1 and S2)" test -n "$OLDK" -a -n "$NEWK" -a -n "$S1" -a -n "$S2" -a "$S1" != "$S2"
mkring() { # mkring VERSION "TRUSTED" KEYFILE [SIGNER]: a simurvan-keyring package, signed by SIGNER (in k1)
    local d=$work/ring-src f=$work/pkgs/simurvan-keyring-$1-any.pkg.tar.zst t
    rm -rf "$d" && mkdir -p "$d/usr/share/pacman/keyrings"
    printf 'pkgname = simurvan-keyring\npkgbase = simurvan-keyring\npkgver = %s\npkgdesc = test\narch = any\nlicense = GPL-3.0-only\nsize = 1\n' "$1" >"$d/.PKGINFO"
    for t in $2; do printf '%s:4:\n' "$t"; done >"$d/usr/share/pacman/keyrings/simurvan-trusted"
    : >"$d/usr/share/pacman/keyrings/simurvan-revoked"
    GNUPGHOME=$KG gpg --batch --dearmor <"$3" >"$d/usr/share/pacman/keyrings/simurvan.gpg"
    tar -C "$d" -cf - .PKGINFO usr | zstd -q -f -o "$f"
    GNUPGHOME=$work/k1 gpg --batch --quiet --yes --local-user "${4:-$OLDK}" --detach-sign -o "$f.sig" "$f" 2>/dev/null
    printf '%s' "$f"
}
kg --armor --export "$OLDK" >"$work/pub-old.asc"
R_OLD=$(mkring 20261128-1 "$OLDK" "$work/pub-old.asc")
R_BOTH=$(mkring 20261213-1 "$OLDK $NEWK" "$work/pub-s1.asc")
R_S2=$(mkring 20270101-1 "$OLDK $NEWK" "$work/pub-s2.asc" "$S1!")
ka() { bash "$ROOT/packaging/keyring-accepts.sh" "$@"; }
check "--holds: the old keyring trusts the old key" ka --holds "$R_OLD" "$OLDK"
refused "--holds: ... but not the new one" "does not trust $NEWK" ka --holds "$R_OLD" "$NEWK" "$S1"
check "--holds: the transition keyring trusts the new key with S1" ka --holds "$R_BOTH" "$NEWK" "$S1"
refused "--holds: ... but does not hold S2 (NO_PUBKEY)" "without its signing key $S2" ka --holds "$R_BOTH" "$NEWK" "$S2"
check "--holds: the next keyring holds S2" ka --holds "$R_S2" "$NEWK" "$S2"
ap=$(mkpkg alpha 5.0-1)
GNUPGHOME=$work/k2 gpg --batch --quiet --yes --local-user "$NEWK" --detach-sign -o "$ap.sig" "$ap" 2>/dev/null
refused "a signature by S2 against the transition keyring: NO_PUBKEY" 'a signature by a key it does not hold \(NO_PUBKEY [0-9A-F]{16,40}\), in simurvan-keyring-20261213-1-any\.pkg\.tar\.zst' ka "$R_BOTH" "$ap.sig" "$ap"
check "... and against the keyring that holds S2" ka "$R_S2" "$ap.sig" "$ap"
refused "a signature by the new key against the old keyring" 'NO_PUBKEY' ka "$R_OLD" "$ap.sig" "$ap"

# Stable, as Key transition leaves it: the lock's files and the
# transition keyring, the database by the old key.
sgg() { jq -r '.releases[] | select(.tag_name == "stable-aarch64") | .assets[] | "\(.name) \(.digest)"' "$st" | sort; }
lockpkg=$(mkpkg alpha 6.0-1)
GNUPGHOME=$work/k1 gpg --batch --quiet --yes --local-user "$OLDK" --detach-sign -o "$lockpkg.sig" "$lockpkg" 2>/dev/null
ex() { env GNUPGHOME="$work/$1" SIG_TRUSTED_FPRS="$OLDK $NEWK" EXACT=1 KEEP_SIGS=1 KEY_FPR="$2" bash "$ROOT/packaging/publish-github.sh" stable-aarch64 "${@:3}"; }
check "stable (key transition): the lock's files and the transition keyring, by the old key" ex k1 "$OLDK" "$lockpkg" "$R_BOTH"
before=$(sgg)
# Promote's reconcile after REPO_KEY_STAGE=new, with a lock that still
# names the keyring from before the key change: the database by the new
# key, the keyring trusting only the old one. Refused, KEEP_SIGS=1 or not.
refused "a reconcile whose lock names a keyring without the new key is refused" \
    'simurvan-keyring-20261128-1-any\.pkg\.tar\.zst, the keyring the new stable-aarch64 database names, does not take' \
    ex k1 "$NEWK" "$lockpkg" "$R_OLD"
check "... and nothing was uploaded or removed" test "$(sgg)" = "$before"
refused "a lock that names no keyring is refused" 'would name no simurvan-keyring' ex k1 "$NEWK" "$lockpkg"
check "... and nothing was uploaded or removed" test "$(sgg)" = "$before"
check "a lock naming the transition keyring goes through, signed by the new key" ex k1 "$NEWK" "$lockpkg" "$R_BOTH"
check "... the database is by the new key's S1" bash -c "curl -fsS -o '$work/sa.db' 'http://127.0.0.1:$port/download/stable-aarch64/simurvan.db' &&
    curl -fsS -o '$work/sa.db.sig' 'http://127.0.0.1:$port/download/stable-aarch64/simurvan.db.sig' &&
    GNUPGHOME='$work/k1' gpg --batch --status-fd 1 --verify '$work/sa.db.sig' '$work/sa.db' 2>/dev/null | grep -q '^\[GNUPG:\] VALIDSIG $S1 .* $NEWK\$'"
check "... and the old keyring is refused from now on, even as the channel's own keyring" bash -c "! GNUPGHOME='$work/k1' SIG_TRUSTED_FPRS='$OLDK $NEWK' EXACT=1 KEEP_SIGS=1 KEY_FPR='$NEWK' bash '$ROOT/packaging/publish-github.sh' stable-aarch64 '$lockpkg' '$R_OLD' >/dev/null 2>&1"

# A new signing subkey (docs/KEY-ROTATION.md): switched in one step (S2's
# secret in CI and a keyring with S2 in the same publish), every machine
# that holds the keyring the channel serves gets NO_PUBKEY on the new
# database before it can install the keyring. Refused; the two steps go
# through.
before=$(sgg)
refused "S2 signing together with the keyring that ships it is refused" \
    'the keyring stable-aarch64 serves now, would refuse this publish' ex k2 "$NEWK" "$lockpkg" "$R_S2"
check "... and nothing was uploaded or removed" test "$(sgg)" = "$before"
check "step 1: the keyring with S2's public half, signed by S1" ex k1 "$NEWK" "$lockpkg" "$R_S2"
check "step 2 (after the wait): S2 signs" ex k2 "$NEWK" "$lockpkg" "$R_S2"
check "... the database is by S2" bash -c "curl -fsS -o '$work/sa.db' 'http://127.0.0.1:$port/download/stable-aarch64/simurvan.db' &&
    curl -fsS -o '$work/sa.db.sig' 'http://127.0.0.1:$port/download/stable-aarch64/simurvan.db.sig' &&
    GNUPGHOME='$work/k2' gpg --batch --status-fd 1 --verify '$work/sa.db.sig' '$work/sa.db' 2>/dev/null | grep -q '^\[GNUPG:\] VALIDSIG $S2 .* $NEWK\$'"
check "Promote's reconcile checks the lock's keyring before it imports the key" \
    bash -c "grep -q 'keyring-accepts.sh --holds \"/tmp/\$k\" \"\$REPO_KEY_FPR\" \"\$REPO_SUBKEY_FPR\"' '$ROOT/.github/workflows/promote.yml'"

printf 'publish-github: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
