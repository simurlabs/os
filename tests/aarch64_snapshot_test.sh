#!/usr/bin/env bash
# simurvan:lane arch
# The aarch64 base copy (ADR 0016, 0017, packaging/aarch64-snapshot.sh)
# against a local stand-in for upstream and for our releases, with
# throwaway keys: `lock` resolves with pacman, checks every file against
# upstream's database and key and writes the lock; `all` takes exactly the
# lock's files (from our release when published, else upstream), signs them
# with our key only, and pacman accepts the copy with SigLevel = Required.
# A changed file, a foreign or missing signature, a set over the asset
# limit, a version-gate failure, a lock for another date, a malformed lock
# and a lock that is not the roots' closure all stop it. Runs as root on
# Arch Linux (CI container); touches nothing outside a temporary directory.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TOOL=(bash "$ROOT/packaging/aarch64-snapshot.sh")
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

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
chmod 755 "$work"
export GNUPGHOME=$work/gnupg
install -d -m700 "$GNUPGHOME"
newkey() { # newkey EMAIL -> fingerprint
    gpg --batch --quick-gen-key --passphrase '' "$1 <$1>" ed25519 sign never 2>/dev/null
    gpg --with-colons --list-keys "$1" 2>/dev/null | awk -F: '/^fpr/ { print $10; exit }'
}
UP_FPR=$(newkey upstream@simurvan.invalid)
KEY_FPR=$(newkey ours@simurvan.invalid)
OTHER_FPR=$(newkey stranger@simurvan.invalid)
export KEY_FPR
gpg --armor --export "$UP_FPR" >"$work/upstream.asc"

# The names resolve starts from: the installer's set and our packages'
# dependencies, never our own packages.
roots=$("${TOOL[@]}" roots)
for n in base linux hyprland greetd snapper cpptrace qt6-declarative base-devel cargo cmake; do
    check "roots include $n" grep -qx -- "$n" <<<"$roots"
done
for n in simurvan simurvan-snapshot simurvan-keyring quickshell; do
    # shellcheck disable=SC2016  # expanded by the inner shell
    check "roots leave out our own $n" bash -c '! grep -qx -- "$1" <<<"$2"' _ "$n" "$roots"
done
# Simurvan's Hyprland is x86_64 only (ADR 0038): on aarch64, Arch Linux
# ARM's hyprland is copied (included above) and the x86_64 build's own
# build dependencies are no roots.
for n in glaze hyprland-protocols hyprwayland-scanner; do
    # shellcheck disable=SC2016  # expanded by the inner shell
    check "roots leave out $n (only Simurvan's x86_64 Hyprland builds with it)" bash -c '! grep -qx -- "$1" <<<"$2"' _ "$n" "$roots"
done

# A tiny aarch64 package: mkpkg OUT NAME VERSION [DEPENDS] [PROVIDES]
mkpkg() {
    python3 - "$@" <<'PY'
import io, sys, tarfile, time
out, name, ver = sys.argv[1:4]
deps = sys.argv[4].split() if len(sys.argv) > 4 else []
prov = sys.argv[5].split() if len(sys.argv) > 5 else []
info = [f"pkgname = {name}", f"pkgbase = {name}", f"pkgver = {ver}",
        "pkgdesc = test", "arch = aarch64", f"builddate = {int(time.time())}", "size = 10"]
info += [f"depend = {d}" for d in deps] + [f"provides = {p}" for p in prov]
path = f"{out}/{name}-{ver}-aarch64.pkg.tar.gz"
with tarfile.open(path, "w:gz") as t:
    for n, data in ((".PKGINFO", ("\n".join(info) + "\n").encode()),
                    (f"usr/share/{name}/v", ver.encode())):
        ti = tarfile.TarInfo(n); ti.size = len(data); ti.mtime = int(time.time())
        t.addfile(ti, io.BytesIO(data))
print(path)
PY
}
up=$work/up
upstream_repo() { # upstream_repo REPO PACKAGE... (signed by the upstream key)
    local d=$up/$1/os/aarch64 p
    mkdir -p -- "$d"
    for p in "${@:2}"; do
        gpg --batch --yes --local-user "$UP_FPR" --detach-sign --no-armor --output "$p.sig" "$p"
    done
    repo-add -q "$d/$1.db.tar.gz" "${@:2}" >/dev/null
}
mkdir -p "$work/build"
a=$(mkpkg "$work/build" app 1.0-1 "libwidget.so tool")
b=$(mkpkg "$work/build" widget 2.0-1 "" "libwidget.so")
c=$(mkpkg "$work/build" tool 1:3.0-1+r2)
u=$(mkpkg "$work/build" unrelated 1.0-1)
mkdir -p "$up/core/os/aarch64" "$up/extra/os/aarch64"
cp "$c" "$up/core/os/aarch64/" && c=$up/core/os/aarch64/$(basename "$c")
cp "$a" "$b" "$u" "$up/extra/os/aarch64/"
a=$up/extra/os/aarch64/$(basename "$a") b=$up/extra/os/aarch64/$(basename "$b") u=$up/extra/os/aarch64/$(basename "$u")
upstream_repo core "$c"
upstream_repo extra "$a" "$b" "$u"
chmod -R a+rX "$up"

# The x86_64 side of the gate: the same versions, one non-gated difference.
x86=$work/x86
x86repo() { # x86repo REPO NAME=VERSION...
    local d=$x86/$1/os/x86_64 nv
    mkdir -p -- "$d" "$work/x86build"
    for nv in "${@:2}"; do
        p=$(mkpkg "$work/x86build" "${nv%%=*}" "${nv#*=}")
        repo-add -q "$d/$1.db.tar.gz" "$p" >/dev/null
    done
}
x86repo core tool=1:3.0-1+r2
x86repo extra app=1.0-1 widget=2.0-2

conf() { # conf FILE [VAR=VALUE...]
    {
        printf 'AARCH64_UPSTREAM=file://%s\nAARCH64_REPOS="core extra"\n' "$up"
        printf 'AARCH64_UPSTREAM_KEY=%s\nAARCH64_UPSTREAM_KEYFILE=%s\n' "$UP_FPR" "$work/upstream.asc"
        printf 'AARCH64_BASE=""\nAARCH64_ASSET_LIMIT=900\nAARCH64_GATE="app tool"\n'
        printf '%s\n' "${@:2}"
    } >"$1"
}
conf "$work/ok.conf"
LOCK=$work/test.lock
SNAP=$(bash -c '. "$1"; echo "$SNAPSHOT"' _ "$ROOT/packaging/snapshot.conf")
run() { # run CONF WORK CMD
    AARCH64_CONF=$1 AARCH64_ROOTS=${ROOTS:-app} AARCH64_LOCK=$LOCK AARCH64_PINNED_URL=file://$work/pinned \
        X86_DB_URL=file://$x86 "${TOOL[@]}" "$3" "$2"
}

w=$work/w
check "lock: resolve, gate and verify upstream" run "$work/ok.conf" "$work/wl" lock
check "the lock names the date" grep -qx "date=$SNAP" "$LOCK"
check "the lock has the three packages" bash -c "[[ \$(grep -cvE '^(#|date=)' '$LOCK') == 3 ]]"
check "with app's file and SHA-256" grep -qxF "$(printf 'extra\tapp\t1.0-1\t%s\t%s' "$(basename "$a")" "$(sha256sum <"$a" | cut -d' ' -f1)")" "$LOCK"
cp "$LOCK" "$work/good.lock"
check "the whole copy from the lock" run "$work/ok.conf" "$w" all
check "pacman pulled in the dependency and the provider" \
    bash -c "[[ \$(cut -f2 '$w/list.tsv' | tr '\n' ' ') == 'tool app widget ' ]]"
check "nothing unrelated is copied" bash -c "! grep -q unrelated '$w/list.tsv'"
check "widget's version difference is listed" grep -q '^differs widget: aarch64 2.0-1, x86_64 2.0-2' "$w/differences"
for r in core extra; do
    check "simurvan-$r database signed by our key" \
        bash -c "gpg --batch --status-fd 1 --verify '$w/repo/$r/simurvan-$r.db.tar.gz.sig' '$w/repo/$r/simurvan-$r.db.tar.gz' 2>/dev/null | grep -q 'VALIDSIG .* $KEY_FPR\$'"
done
check "a copied package is signed by our key, not upstream's" \
    bash -c "gpg --batch --status-fd 1 --verify '$w/repo/extra/$(basename "$a").sig' '$w/repo/extra/$(basename "$a")' 2>/dev/null | grep -q 'VALIDSIG .* $KEY_FPR\$'"
check "the copied bytes are upstream's" cmp "$a" "$w/repo/extra/$(basename "$a")"
# An epoch's ":" and a "+" would be renamed by GitHub: the copy uses
# names GitHub keeps, and pacman still installs the package by them.
check "a file name GitHub keeps" test -f "$w/repo/core/tool-1_3.0-1_r2-aarch64.pkg.tar.gz"
check "no file name outside [A-Za-z0-9._-]" bash -c "! find '$w/repo' -type f -printf '%f\\n' | grep -q '[^A-Za-z0-9._-]'"

# pacman, trusting only our key, with signatures required, installs the
# whole set from the copy into an empty root (pacman -Sw would not check
# package signatures).
pg=$work/pacman-gnupg
pacman-key --gpgdir "$pg" --init >/dev/null 2>&1
gpg --armor --export "$KEY_FPR" >"$work/ours.asc"
pacman-key --gpgdir "$pg" --add "$work/ours.asc" >/dev/null 2>&1
pacman-key --gpgdir "$pg" --lsign-key "$KEY_FPR" >/dev/null 2>&1
chmod -R a+rX "$w/repo"
{
    printf '[options]\nArchitecture = aarch64\nSigLevel = Required\n'
    printf '[simurvan-core]\nServer = file://%s/repo/core\n' "$w"
    printf '[simurvan-extra]\nServer = file://%s/repo/extra\n' "$w"
} >"$work/client.conf"
client() { # client NAME pacman-args...: in an empty root of its own
    local r=$work/client-$1
    shift
    mkdir -p -- "$r/root" "$r/db" "$r/cache"
    pacman --config "$work/client.conf" --gpgdir "$pg" --root "$r/root" --dbpath "$r/db" \
        --cachedir "$r/cache" --noconfirm --disable-sandbox "$@"
}
check "pacman (signatures required) installs from the copy" client good -Sy app
check "with the dependency and the provider" test -f "$work/client-good/root/usr/share/widget/v"
check "and the renamed package, at its own version" \
    bash -c "[[ \$(cat '$work/client-good/root/usr/share/tool/v') == 1:3.0-1+r2 ]]"
printf 'x' | dd of="$w/repo/extra/$(basename "$a")" bs=1 seek=100 conv=notrunc status=none
refuse "pacman refuses a changed copied package" 'signature|corrupted|invalid' client changed -Sy app

# Upstream problems stop the copy.
cp "$a" "$work/a.good"
printf 'x' | dd of="$a" bs=1 seek=100 conv=notrunc status=none
refuse "a file that differs from upstream's database" 'SHA-256 does not match' run "$work/ok.conf" "$work/w2" lock
cp "$work/a.good" "$a"
mv "$a.sig" "$work/a.sig.good"
refuse "a file without a signature" 'download failed|no valid signature' run "$work/ok.conf" "$work/w3" lock
gpg --batch --yes --local-user "$OTHER_FPR" --detach-sign --no-armor --output "$a.sig" "$a"
refuse "a file signed by another key" 'no valid signature' run "$work/ok.conf" "$work/w4" lock
refuse "the same, taken from the lock" 'no valid signature' run "$work/ok.conf" "$work/w4b" all
mv "$work/a.sig.good" "$a.sig"
check "the good upstream copies again" run "$work/ok.conf" "$work/w5" all
check "and the lock it writes is the same" bash -c "cp '$LOCK' '$work/l.tmp' && AARCH64_CONF='$work/ok.conf' AARCH64_ROOTS=app AARCH64_LOCK='$work/l.tmp' X86_DB_URL='file://$x86' ${TOOL[*]} lock '$work/w5b' && cmp '$work/l.tmp' '$work/good.lock'"

# The lock is the copy (ADR 0017).
cp "$a" "$work/a.good"
printf 'x' | dd of="$a" bs=1 seek=100 conv=notrunc status=none
gpg --batch --yes --local-user "$UP_FPR" --detach-sign --no-armor --output "$a.sig" "$a"
refuse "upstream changed a locked file (validly signed)" "does not match the lock" run "$work/ok.conf" "$work/w9" all
cp "$work/a.good" "$a"
gpg --batch --yes --local-user "$UP_FPR" --detach-sign --no-armor --output "$a.sig" "$a"
sed "s/^date=.*/date=1999\/01\/01/" "$work/good.lock" >"$LOCK"
refuse "a lock for another date" 'the lock is for 1999/01/01' run "$work/ok.conf" "$work/w10" all
sed '3a extra\tbroken' "$work/good.lock" >"$LOCK"
refuse "a malformed lock" 'malformed' run "$work/ok.conf" "$work/w11" all
cp "$work/good.lock" "$LOCK"
ROOTS="app unrelated" refuse "a root added without a new lock" 'do not resolve|not exactly' run "$work/ok.conf" "$work/w12" all
printf 'extra\tunrelated\t1.0-1\t%s\t%s\n' "$(basename "$u")" "$(sha256sum <"$u" | cut -d' ' -f1)" >>"$LOCK"
refuse "a lock with a package the roots do not need" 'not exactly' run "$work/ok.conf" "$work/w13" all
cp "$work/good.lock" "$LOCK"

# Once a date is published, its files come from our release, not upstream
# (which may have moved on): here upstream no longer has app at all.
tag_of() { AARCH64_CONF=$work/ok.conf "${TOOL[@]}" tag "$1"; }
for r in core extra; do
    d=$work/pinned/$(tag_of "$r")
    mkdir -p -- "$d"
    cp -- "$work/w5/repo/$r/"* "$d/"
    cp -- "$work/w5/repo/$r/simurvan-$r.db.tar.gz" "$d/simurvan-$r.db"
done
mv "$a" "$work/a.moved"
check "a published date copies from our release" run "$work/ok.conf" "$work/w14" all
check "the same bytes as before" cmp "$work/a.moved" "$work/w14/repo/extra/$(basename "$a")"
printf 'x' >>"$work/pinned/$(tag_of extra)/$(basename "$a")"
refuse "our release with a changed file" 'does not match the lock' run "$work/ok.conf" "$work/w15" all
rm -rf "$work/pinned"
refuse "neither our release nor upstream has a locked file" 'download failed' run "$work/ok.conf" "$work/w16" all
# Waiting is for the network only. With curl and sleep logged: a missing
# file:// file fails at once, with no retries and no pauses (the two
# refusals above each waited three and a half minutes for one, CI
# 2026-12-31); one missing over http still gets curl's retries and the
# passes after a pause (GitHub's release storage, 2026-12-02).
stub=$work/stub
mkdir -p "$stub"
real_curl=$(command -v curl)
cat >"$stub/curl" <<EOF
#!/bin/sh
printf 'curl %s\n' "\$*" >>"$work/calls"
for a; do case \$a in http:*) exit 7 ;; esac; done
exec "$real_curl" "\$@"
EOF
cat >"$stub/sleep" <<EOF
#!/bin/sh
printf 'sleep %s\n' "\$*" >>"$work/calls"
EOF
chmod +x "$stub/curl" "$stub/sleep"
: >"$work/calls"
PATH=$stub:$PATH refuse "a missing file:// file (logged)" 'download failed' run "$work/ok.conf" "$work/w17" all
check "a missing file:// file: no pause" bash -c "! grep -q '^sleep' '$work/calls'"
check "a missing file:// file: no curl retries" bash -c "grep -q '^curl .*file:.*$(basename "$a")' '$work/calls' && ! grep -q '^curl .*--retry-all-errors.*file:' '$work/calls'"
conf "$work/http.conf" AARCH64_UPSTREAM=http://simurvan.invalid
: >"$work/calls"
PATH=$stub:$PATH refuse "a file missing over http (logged)" 'download failed' \
    env AARCH64_CONF="$work/http.conf" AARCH64_PINNED_URL=http://simurvan.invalid/pinned AARCH64_ROOTS=app AARCH64_LOCK="$LOCK" X86_DB_URL="file://$x86" "${TOOL[@]}" all "$work/w18"
check "a file missing over http: curl retries" grep -q '^curl .*--retry-all-errors.*http://simurvan.invalid/core/os/aarch64/' "$work/calls"
check "a file missing over http: three more passes after a pause" bash -c "[[ \$(grep -c '^sleep 30\$' '$work/calls') == 3 ]]"
mv "$work/a.moved" "$a"
# A large batch missing over the network still gets every pass. The pass
# check reads the whole list: one that stops at the first network URL closes
# the pipe on the rest, and under pipefail that ended the passes early
# (Greptile on #469). 300 pairs of 4 KB URLs are far more than a pipe holds.
big=$work/big
mkdir -p "$big"
pad=$(printf '%04000d' 0)
for ((i = 0; i < 300; i++)); do printf 'http://simurvan.invalid/%s/%d\n%s/f%d\n' "$pad" "$i" "$big" "$i"; done >"$work/big.pairs"
dl_fns=$(sed -n '/^say()/p; /^download() {/,/^}/p; /^missing()/p' "$ROOT/packaging/aarch64-snapshot.sh")
: >"$work/calls"
PATH=$stub:$PATH refuse "a large batch missing over http" 'missing: http' bash -c "set -Eeuo pipefail; $dl_fns
DOWNLOAD_PASSES=4 download <'$work/big.pairs'"
check "a large batch missing over http: three more passes after a pause" bash -c "[[ \$(grep -c '^sleep 30\$' '$work/calls') == 3 ]]"

conf "$work/small.conf" AARCH64_ASSET_LIMIT=5
refuse "a repository over the asset limit" 'over 5' run "$work/small.conf" "$work/w6" all
conf "$work/gate.conf" 'AARCH64_GATE="app widget"'
refuse "a gated package with another version on x86_64" 'GATE widget' run "$work/gate.conf" "$work/w7" lock
refuse "the same, from the lock" 'GATE widget' run "$work/gate.conf" "$work/w7b" all
refuse "a name upstream does not have" 'cannot resolve' \
    env AARCH64_CONF="$work/ok.conf" AARCH64_ROOTS=nosuchpackage X86_DB_URL="file://$x86" "${TOOL[@]}" resolve "$work/w8"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
