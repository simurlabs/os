#!/usr/bin/env bash
# simurvan:lane repo
# Publishing the aarch64 copy (ADR 0017, packaging/publish-aarch64.sh)
# against a local stand-in for GitHub's release API
# (tests/fixtures/github_releases_mock.py): a new date is uploaded as a
# draft, checked and only then made public, never as "latest"; a second
# run changes nothing; a published release that differs from the copy, an
# upload GitHub renamed or changed, and a failed upload are all handled
# without ever publishing something incomplete. Needs python3, curl, jq;
# no root, nothing outside a temporary directory.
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
refuse() { # refuse <name> <pattern> <cmd...>: must fail, with pattern in its output
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}

work=$(mktemp -d)
srv=''
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf -- "$work"' EXIT
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$work/gh"
python3 "$ROOT/tests/fixtures/github_releases_mock.py" "$port" "$work/gh" &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null -H 'Authorization: Bearer test-token' "http://127.0.0.1:$port/repos/o/r/releases" && break; sleep 0.1; done

# A copy as aarch64-snapshot.sh all leaves it: two repositories, packages
# with signatures, signed databases (contents do not matter here).
W=$work/w
mkdir -p "$W/repo/core" "$W/repo/extra"
: >"$W/locked"
printf 'core\ttool\t1:3.0-1+r2\ttool-1:3.0-1+r2-aarch64.pkg.tar.zst\nextra\tapp\t1.0-1\tapp-1.0-1-aarch64.pkg.tar.zst\n' >"$W/list.tsv"
for f in core/tool-1_3.0-1_r2-aarch64.pkg.tar.zst extra/app-1.0-1-aarch64.pkg.tar.zst extra/widget-2.0-1-aarch64.pkg.tar.zst; do
    head -c 3000 /dev/urandom >"$W/repo/$f"
    head -c 100 /dev/urandom >"$W/repo/$f.sig"
done
for r in core extra; do
    for n in db files; do
        head -c 500 /dev/urandom >"$W/repo/$r/simurvan-$r.$n.tar.gz"
        head -c 100 /dev/urandom >"$W/repo/$r/simurvan-$r.$n.tar.gz.sig"
        ln -sf "simurvan-$r.$n.tar.gz" "$W/repo/$r/simurvan-$r.$n"
    done
done
export GH_TOKEN=test-token PUBLISH_API=http://127.0.0.1:$port PUBLISH_UPLOADS=http://127.0.0.1:$port
publish() { bash "$ROOT/packaging/publish-aarch64.sh" "$W"; }
state() { jq "$1" "$work/gh/state.json"; }
core_tag=$(bash "$ROOT/packaging/aarch64-snapshot.sh" tag core)
extra_tag=$(bash "$ROOT/packaging/aarch64-snapshot.sh" tag extra)
check "the tag names the repository and the date" bash -c "[[ $core_tag =~ ^aarch64-core-[0-9]{4}\\.[0-9]{2}\\.[0-9]{2}\$ ]]"

# A failed upload leaves a partial asset; the retry replaces it.
printf 'fail-upload app-1.0-1-aarch64.pkg.tar.zst\n' >"$work/gh/faults"
check "a new date publishes" publish
check "two releases, both public" bash -c "[[ \$(jq '[.releases[] | select(.draft | not)] | length' '$work/gh/state.json') == 2 ]]"
check "never the latest release" bash -c "[[ \$(jq -r '[.releases[].make_latest] | unique | join(\",\")' '$work/gh/state.json') == false ]]"
check "every asset of simurvan-core" bash -c "[[ \$(jq -r --arg t '$core_tag' '.releases[] | select(.tag_name == \$t) | [.assets[].name] | sort | join(\" \")' '$work/gh/state.json') == 'simurvan-core.db simurvan-core.db.sig simurvan-core.files simurvan-core.files.sig tool-1_3.0-1_r2-aarch64.pkg.tar.zst tool-1_3.0-1_r2-aarch64.pkg.tar.zst.sig' ]]"
check "simurvan-extra: 4 package files and 4 database files" bash -c "[[ \$(jq --arg t '$extra_tag' '.releases[] | select(.tag_name == \$t) | .assets | length' '$work/gh/state.json') == 8 ]]"
check "the failed upload was retried, no partial asset left" bash -c "[[ \$(jq '[.releases[].assets[] | select(.state != \"uploaded\")] | length' '$work/gh/state.json') == 0 ]]"
check "uploaded bytes are the local files" bash -c "[[ \$(jq -r --arg t '$extra_tag' '.releases[] | select(.tag_name == \$t) | .assets[] | select(.name == \"app-1.0-1-aarch64.pkg.tar.zst\") | .digest' '$work/gh/state.json') == sha256:\$(sha256sum <'$W/repo/extra/app-1.0-1-aarch64.pkg.tar.zst' | cut -d' ' -f1) ]]"
# The databases went up last.
check "databases uploaded after every package" bash -c "jq -r --arg t '$extra_tag' '.releases[] | select(.tag_name == \$t) | .assets[].name' '$work/gh/state.json' | awk '/^simurvan-/ { db = 1; next } db { exit 1 }'"

before=$(cat "$work/gh/state.json")
check "a second run" publish
check "changes nothing" bash -c "[[ \$(cat '$work/gh/state.json') == '$before' ]]"
# Databases are signed again on every run: a published release keeps its own.
head -c 500 /dev/urandom >"$W/repo/core/simurvan-core.db.tar.gz"
check "a re-signed database does not touch a published date" publish
check "still unchanged" bash -c "[[ \$(cat '$work/gh/state.json') == '$before' ]]"

# A published date is never changed.
cp "$W/repo/extra/app-1.0-1-aarch64.pkg.tar.zst" "$work/app.good"
printf 'x' >>"$W/repo/extra/app-1.0-1-aarch64.pkg.tar.zst"
refuse "a published package that differs from the copy" 'never changed' publish
cp "$work/app.good" "$W/repo/extra/app-1.0-1-aarch64.pkg.tar.zst"
head -c 3000 /dev/urandom >"$W/repo/extra/new-1-1-aarch64.pkg.tar.zst"
head -c 100 /dev/urandom >"$W/repo/extra/new-1-1-aarch64.pkg.tar.zst.sig"
refuse "a package added to a published date" 'never changed' publish
rm -f "$W/repo/extra/new-1-1-aarch64.pkg.tar.zst"*
check "unchanged after the refusals" bash -c "[[ \$(cat '$work/gh/state.json') == '$before' ]]"

# A new date: an upload GitHub stores under another name, or with other
# bytes, leaves the release a draft; the next run removes it and starts again.
rm -f "$work/gh/state.json"
printf 'rename-upload tool-1_3.0-1_r2-aarch64.pkg.tar.zst\n' >"$work/gh/faults"
refuse "an asset stored under another name" 'stored .* as' publish
check "that release stays a draft" bash -c "[[ \$(jq '[.releases[] | select(.draft)] | length' '$work/gh/state.json') == 1 ]]"
printf 'corrupt-upload simurvan-core.db.sig\n' >"$work/gh/faults"
refuse "an asset with other bytes" 'not the local files' publish
check "still a draft, nothing public" bash -c "[[ \$(jq '[.releases[] | select(.draft | not)] | length' '$work/gh/state.json') == 0 ]]"
check "the next run replaces the draft and publishes" publish
check "exactly two releases, both public" bash -c "[[ \$(jq '[.releases[] | select(.draft | not)] | length' '$work/gh/state.json') == 2 && \$(jq '.releases | length' '$work/gh/state.json') == 2 ]]"

refuse "no token" 'GH_TOKEN' env -u GH_TOKEN bash "$ROOT/packaging/publish-aarch64.sh" "$W"
rm -f "$W/locked"
refuse "a copy not made from the lock" 'not a copy made from the lock' publish

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
