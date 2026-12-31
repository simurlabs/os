#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0307: Packages builds and publishes a commit once. commit-published.sh
# finds [simurvan]'s package of a commit in a pacman database by the commit
# in its version, and only that package's; packages.yml asks it before the
# build and again inside the publish group, so a manual dispatch beside the
# run CI started (2026-12-23: 8e3ecc90, 7b07a674, f964436d, 1899e66c) no
# longer fails on "already published with other contents". Needs bash,
# tar, gzip, awk; nothing outside a temporary directory.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
S=$ROOT/packaging/commit-published.sh
W=$ROOT/.github/workflows/packages.yml
PASS=0 FAIL=0
ok() { if eval "$2"; then PASS=$((PASS + 1)); echo "ok   $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
db() { # db NAME FILE... : a pacman database holding these package files
    local d=$work/$1 f
    shift
    mkdir -p "$d"
    for f in "$@"; do
        mkdir -p "$d/${f%-x86_64.pkg.tar.zst}"
        printf '%%FILENAME%%\n%s\n\n%%NAME%%\nx\n' "$f" >"$d/${f%-x86_64.pkg.tar.zst}/desc"
    done
    tar -czf "$d.db" -C "$d" .
}
db pub simurvan-0.1.0alpha1.r1998.g1899e66c-1-x86_64.pkg.tar.zst simurvan-keyring-20261201-1-any.pkg.tar.zst quickshell-0.3.2-1-x86_64.pkg.tar.zst
db other simurvan-0.1.0alpha1.r1997.g7b07a674-1-x86_64.pkg.tar.zst simurvan-keyring-1899e66c-1-x86_64.pkg.tar.zst
ok "a commit already published is found, by its full id" "[[ \$(bash '$S' '$work/pub.db' 1899e66cfb46275c38d0d6ba53e43cafe51bb606) == simurvan-0.1.0alpha1.r1998.g1899e66c-1-x86_64.pkg.tar.zst ]]"
ok "a commit not published is not found" "bash '$S' '$work/other.db' 1899e66cfb46275c38d0d6ba53e43cafe51bb606 >/dev/null; [[ \$? -eq 1 ]]"
ok "only [simurvan]'s own package names a commit (another package's version is not it)" "bash '$S' '$work/other.db' 1899e66c >/dev/null; [[ \$? -eq 1 ]]"
ok "an unreadable database is an error, never 'not published'" "bash '$S' '$work/none.db' 1899e66c 2>/dev/null; [[ \$? -eq 2 ]]"
printf 'junk' >"$work/junk.db"
ok "a file that is not a database is an error" "bash '$S' '$work/junk.db' 1899e66c 2>/dev/null; [[ \$? -eq 2 ]]"
ok "a SHA that is not a commit id is an error" "bash '$S' '$work/pub.db' 'g1899*' 2>/dev/null; [[ \$? -eq 2 ]]"
# shellcheck disable=SC2034  # read by the checks through eval
w=$(cat "$W")
ok "packages.yml: the build asks first and builds nothing for a published commit" "grep -q 'bash packaging/commit-published.sh testing.db \"\$SHA\"' <<<\"\$w\" && grep -q 'published=true' <<<\"\$w\""
ok "packages.yml: nothing is downloaded, signed or published for it" "[[ \$(awk '/^  publish:/,/^  nonfree-build:/' '$W' | grep -c \"if: needs.build.outputs.published != 'true'\") -eq 5 ]] && grep -q \"if: steps.build.outputs.published != 'true'\" <<<\"\$w\""
ok "packages.yml: the publish job still runs for it, so a failed mirror copy is made again" "! awk '/^  publish:/,/^  nonfree-build:/' '$W' | grep -E '^    if:.*published' && awk '/^  publish:/,/^  nonfree-build:/' '$W' | awk '/Copy to the Codeberg mirror/,0' | grep -q 'mirror-sync.sh \"\$CHANNEL\"' && ! awk '/^  publish:/,/^  nonfree-build:/' '$W' | awk '/Copy to the Codeberg mirror/,0' | grep -q 'outputs.published'"
ok "packages.yml: the publish asks again on the database the API holds now, not the public link" "awk '/^  publish:/,/^  nonfree-build:/' '$W' | grep -q 'PUBLISH_COMMIT=\$SHA KEEP_SIGS=1 KEY_FPR=\$REPO_KEY_FPR bash packaging/publish-github.sh \"\$CHANNEL\"' && ! awk '/^  publish:/,/^  nonfree-build:/' '$W' | grep -q 'REPO_URL/testing'"
P=$ROOT/packaging/publish-github.sh
# shellcheck disable=SC2016  # the literal text of the script
dl=$(grep -n 'gh_download "\$id" "\$repo/\$REPO_NAME' "$P" | head -n1 | cut -d: -f1)
# shellcheck disable=SC2016
ask=$(grep -n 'commit-published.sh" "\$repo/\$REPO_NAME.db.tar.gz" "\$PUBLISH_COMMIT"' "$P" | head -n1 | cut -d: -f1)
ok "publish-github.sh asks after its own API read of the database" "[[ -n '$dl' && -n '$ask' ]] && (( ${ask:-0} > ${dl:-0} ))"
ok "the strict contents check of publish-github.sh is unchanged" "grep -q 'is already published with other contents: bump its pkgrel' '$ROOT/packaging/publish-github.sh'"
echo "commit published: $PASS passed, $FAIL failed"
((FAIL == 0))
