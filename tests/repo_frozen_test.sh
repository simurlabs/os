#!/usr/bin/env bash
# The ISO E2E's frozen copy of the simurvan channels, before a VM:
#
# - tests/e2e/freeze-repo.sh, against stand-in channels signed with
#   throwaway keys: a whole copy (each database with its signature, the
#   packages it names with theirs, but those left out); by default the
#   channels a fresh install reads; any trusted key accepted, a signing
#   subkey by its primary; refused, nothing frozen and an earlier copy
#   kept: a database or a package signed by a key that is not trusted,
#   alone or beside a trusted one, or by a trusted key that has expired,
#   a package that is not the database's,
#   one that is gone, an entry that names a path; a database and
#   signature out of step (a publish) downloaded again until they agree,
#   and a failure that says so when they never do;
# - tests/e2e/repo-frozen-lib.sh's e2e_repo_frozen, on the pacman.conf
#   pacman-repo.sh writes: every simurvan server becomes the frozen copy,
#   once per section, every other line as it was, the file's mode kept;
#   a file with nothing to move, or a server it cannot move, is refused
#   and left unchanged; and its e2e_repo_frozen_only (iso-guest.sh's
#   check), with a stand-in pacman-conf: the moved file passes, the
#   installer's own, other signature levels, a live server beside the
#   frozen one or any other line changed fail;
# - that it cannot leak: nothing outside tests/ and the two workflows
#   that run them names the frozen copy or its tools, and nothing that goes
#   into the ISO, a package or an installed system names the runner; pacman-repo.sh
#   refuses it as a repository (it is not https://), from the machine's
#   /etc/simurvan/repo.conf too; only the ISO E2E install job freezes,
#   leaving out only what a hardware row alone installs; iso-live.sh keeps
#   the installer's pacman.conf before it changes the servers, and
#   iso-guest.sh holds that copy to what a real install has.
#
# Needs bash, coreutils, curl, gpg, tar with gzip, python3 with PyYAML,
# git; no network, no root.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
FREEZE=$ROOT/tests/e2e/freeze-repo.sh
LIB=$ROOT/tests/e2e/repo-frozen-lib.sh
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 25 <<<"$out")"
    fi
}
fails() { ! "$@"; }
W=$(mktemp -d)
trap 'gpgconf --homedir "$W/g" --kill all 2>/dev/null; rm -rf -- "$W"' EXIT
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"

# ------------------------------------------------------------ the keys
# OLD and NEW are trusted (NEW signs with its subkey, as CI does, ADR
# 0144); OTHER is in the keyring but not trusted, as a revoked key is.
install -d -m700 "$W/g"
G() { gpg --homedir "$W/g" --batch --quiet --pinentry-mode loopback --passphrase '' "$@"; }
G --quick-generate-key 'Old <old@test.invalid>' ed25519 sign never
G --quick-generate-key 'New <new@test.invalid>' ed25519 cert never
G --quick-generate-key 'Other <other@test.invalid>' ed25519 sign never
fpr() { G --with-colons --list-keys "$1" | awk -F: '$1 == "fpr" { print $10; exit }'; }
OLD=$(fpr old@test.invalid) NEW=$(fpr new@test.invalid) OTHER=$(fpr other@test.invalid)
G --quick-add-key "$NEW" ed25519 sign never
NEWSUB=$(G --with-colons --list-keys "$NEW" | awk -F: '$1 == "fpr" { n++ } $1 == "fpr" && n == 2 { print $10; exit }')
G --armor --export "$OLD" "$NEW" "$OTHER" >"$W/keyring.asc"
check "the test keys are made (two trusted, NEW signing with a subkey, one not trusted)" \
    bash -c "[[ -n '$OLD' && -n '$NEW' && -n '$NEWSUB' && -n '$OTHER' && '$NEWSUB' != '$NEW' && -s '$W/keyring.asc' ]]"
sign() { # sign KEY FILE...: each FILE.sig, by KEY ("!" for the subkey itself)
    local k=$1 f
    shift
    for f in "$@"; do G --yes --local-user "$k" --detach-sign --no-armor --output "$f.sig" "$f"; done
}
both() { # both KEY1 KEY2 FILE: FILE.sig holds two signatures
    G --yes --local-user "$1" --local-user "$2" --detach-sign --no-armor --output "$3.sig" "$3"
}

# ------------------------------------------------------------ the channels
# srv/<channel>/: the database (pacman's name for it), its signature, the
# packages. mkchannel CHANNEL DB NAME...: a package NAME-1-1 each.
SRV=$W/srv
mkchannel() {
    local ch=$1 db=$2 n d
    shift 2
    rm -rf -- "${SRV:?}/$ch" "$W/db-$ch"
    mkdir -p -- "$SRV/$ch" "$W/db-$ch"
    for n in "$@"; do
        head -c 4096 /dev/urandom >"$SRV/$ch/$n-1-1-x86_64.pkg.tar.zst"
        d=$W/db-$ch/$n-1-1
        mkdir -p -- "$d"
        printf '%%FILENAME%%\n%s\n\n%%NAME%%\n%s\n\n%%VERSION%%\n1-1\n\n%%SHA256SUM%%\n%s\n\n' \
            "$n-1-1-x86_64.pkg.tar.zst" "$n" "$(sha256sum "$SRV/$ch/$n-1-1-x86_64.pkg.tar.zst" | cut -d' ' -f1)" >"$d/desc"
        sign "$OLD" "$SRV/$ch/$n-1-1-x86_64.pkg.tar.zst"
    done
    redb "$ch" "$db"
}
redb() { # redb CHANNEL DB: the database again from db-CHANNEL, signed by OLD
    (cd "$W/db-$1" && tar -czf "$SRV/$1/$2.db" -- *)
    sign "$OLD" "$SRV/$1/$2.db"
}
fresh() { # the two channels as published: testing (a, b, big; b signed by NEW's subkey), testing-nonfree (nv)
    mkchannel testing "$REPO_NAME" a b big
    sign "$NEWSUB!" "$SRV/testing/b-1-1-x86_64.pkg.tar.zst"
    mkchannel "testing$NONFREE_SUFFIX" "$NONFREE_NAME" nv
}

# curl on PATH: the real one, but while $W/stale-left counts down, a
# database's signature is the one before (stale.sig in its channel), as
# the public link can serve during a publish. Every .db.sig asked is
# logged.
REAL_CURL=$(command -v curl)
mkdir -p "$W/bin"
cat >"$W/bin/curl" <<CURL
#!/usr/bin/env bash
url=\${!#}
if [[ \$url == *.db.sig ]]; then
    echo "\$url" >>"$W/sig-asks"
    left=\$(cat "$W/stale-left" 2>/dev/null || echo 0)
    if ((left > 0)); then
        echo \$((left - 1)) >"$W/stale-left"
        set -- "\${@:1:\$#-1}" "\${url%/*}/stale.sig"
    fi
fi
exec "$REAL_CURL" "\$@"
CURL
chmod +x "$W/bin/curl"

# freeze ARGS...: freeze-repo.sh against the stand-in, quick.
freeze() {
    env PATH="$W/bin:$PATH" FREEZE_REPO_URL="file://$SRV" FREEZE_KEYRING="$W/keyring.asc" \
        FREEZE_TRUSTED_FPRS="$OLD $NEW" FREEZE_DELAY=0 FREEZE_TRIES="${TRIES:-3}" bash "$FREEZE" "$@"
}
fresh
OUT=$W/out/repo
check "a whole copy: every database and package with its signature, checked" freeze "$OUT" --without big testing "testing$NONFREE_SUFFIX"
check "testing: the database and signature as published" bash -c "cmp -s '$SRV/testing/$REPO_NAME.db' '$OUT/testing/$REPO_NAME.db' && cmp -s '$SRV/testing/$REPO_NAME.db.sig' '$OUT/testing/$REPO_NAME.db.sig'"
check "testing: each package and its signature, byte for byte" bash -c "for f in a b; do for s in '' .sig; do cmp -s '$SRV/testing/'\$f'-1-1-x86_64.pkg.tar.zst'\$s '$OUT/testing/'\$f'-1-1-x86_64.pkg.tar.zst'\$s || exit 1; done; done"
check "a package left out (--without) is not downloaded; its database entry stays" bash -c "[[ ! -e '$OUT/testing/big-1-1-x86_64.pkg.tar.zst' ]] && tar -tzf '$OUT/testing/$REPO_NAME.db' | grep -qx 'big-1-1/desc'"
check "the nonfree channel under its own database name" bash -c "[[ -s '$OUT/testing$NONFREE_SUFFIX/$NONFREE_NAME.db' && -s '$OUT/testing$NONFREE_SUFFIX/$NONFREE_NAME.db.sig' && -s '$OUT/testing$NONFREE_SUFFIX/nv-1-1-x86_64.pkg.tar.zst.sig' ]]"
check "nothing else is in the copy" bash -c "[[ \$(find '$OUT' -type f | wc -l) == 10 ]]"
said=$(freeze "$W/out2" --without big testing 2>&1)
check "it says what it froze: the database's sha256, its signer, what was left out" \
    grep -qF "testing: $REPO_NAME.db $(sha256sum "$SRV/testing/$REPO_NAME.db" | cut -d' ' -f1), signed by $OLD; 2 of 3 packages with their signatures, left out: big" <<<"$said"

rm -rf -- "$W/out3"
check "by default, the channels a fresh install reads (REPO_CHANNEL and its nonfree channel)" bash -c "
    env PATH='$W/bin:$PATH' FREEZE_REPO_URL='file://$SRV' FREEZE_KEYRING='$W/keyring.asc' FREEZE_TRUSTED_FPRS='$OLD $NEW' FREEZE_DELAY=0 \
        bash '$FREEZE' '$W/out3' --without big >/dev/null &&
    [[ \$(ls '$W/out3' | tr '\n' ' ') == '$REPO_CHANNEL $REPO_CHANNEL$NONFREE_SUFFIX ' ]]"

# Any trusted key: the database signed by NEW's subkey (REPO_KEY_STAGE=new).
sign "$NEWSUB!" "$SRV/testing/$REPO_NAME.db"
check "a database signed by the other trusted key, through its signing subkey, is taken" freeze "$W/out4" --without big testing
said=$(freeze "$W/out4" --without big testing 2>&1)
check "the signer named is the subkey's primary" grep -qF "signed by $NEW;" <<<"$said"

# Refusals: nothing frozen, and the copy already there kept.
before=$(find "$OUT" -type f -exec sha256sum {} + | sort)
kept() { [[ $(find "$OUT" -type f -exec sha256sum {} + | sort) == "$before" ]]; }
refused() { # refused NAME PATTERN: freeze-repo.sh fails saying PATTERN, OUT unchanged
    local out
    out=$(freeze "$OUT" --without big testing 2>&1) && { echo "it passed: $out"; return 1; }
    grep -qE -- "$2" <<<"$out" || { echo "$out"; return 1; }
    kept || { echo "the copy already there changed"; return 1; }
}
fresh
sign "$OTHER" "$SRV/testing/$REPO_NAME.db"
check "a database signed by a key not trusted is refused, the copy there kept" refused untrusted-db 'do not verify together by a trusted key'
fresh
both "$OLD" "$OTHER" "$SRV/testing/$REPO_NAME.db"
check "a database with a trusted and an untrusted signature is refused (pacman refuses it)" refused two-sigs 'do not verify together by a trusted key'
fresh
sign "$OTHER" "$SRV/testing/a-1-1-x86_64.pkg.tar.zst"
check "a package signed by a key not trusted is refused" refused untrusted-pkg 'a-1-1-x86_64\.pkg\.tar\.zst\.sig is not a good signature .* by a trusted key'
# A trusted key that has expired since it signed: gpg calls the signature
# good and exits 0 (EXPKEYSIG, VALIDSIG), pacman refuses it.
fresh
G --quick-generate-key 'Expiring <exp@test.invalid>' ed25519 sign seconds=3
EXP=$(fpr exp@test.invalid)
sign "$EXP" "$SRV/testing/$REPO_NAME.db"
G --armor --export "$OLD" "$NEW" "$OTHER" "$EXP" >"$W/keyring-exp.asc"
sleep 4
check "a database signed by a trusted key that has expired is refused" bash -c "
    out=\$(env PATH='$W/bin:$PATH' FREEZE_REPO_URL='file://$SRV' FREEZE_KEYRING='$W/keyring-exp.asc' FREEZE_TRUSTED_FPRS='$OLD $NEW $EXP' FREEZE_DELAY=0 FREEZE_TRIES=1 \
        bash '$FREEZE' '$W/out7' --without big testing 2>&1) && exit 1
    grep -q 'do not verify together by a trusted key' <<<\"\$out\" && [[ ! -e '$W/out7' ]]"
fresh
printf 'changed' >>"$SRV/testing/b-1-1-x86_64.pkg.tar.zst"
sign "$OLD" "$SRV/testing/b-1-1-x86_64.pkg.tar.zst"
check "a package that is not the database's (sha256) is refused, even signed" refused sha 'b-1-1-x86_64\.pkg\.tar\.zst is not the file its database names'
fresh
rm -f "$SRV/testing/a-1-1-x86_64.pkg.tar.zst.sig"
check "a package's signature gone is refused" refused gone 'a-1-1-x86_64\.pkg\.tar\.zst or its \.sig, named by the database, cannot be downloaded'
fresh
mkdir -p "$W/db-testing/evil-1-1"
printf '%%FILENAME%%\n../evil-1-1-x86_64.pkg.tar.zst\n\n%%NAME%%\nevil\n\n%%SHA256SUM%%\n%s\n' "$(printf x | sha256sum | cut -d' ' -f1)" >"$W/db-testing/evil-1-1/desc"
redb testing "$REPO_NAME"
check "an entry that names a path, not a file, is refused" refused path "has an entry that is not a package's file"
check "and nothing was written beside the copy" bash -c "[[ ! -e '$W/out/evil-1-1-x86_64.pkg.tar.zst' && ! -e '$OUT/evil-1-1-x86_64.pkg.tar.zst' ]]"

# A publish: the database and its signature out of step for a while.
fresh
cp "$SRV/testing/$REPO_NAME.db.sig" "$W/good.sig"
printf 'the database before\n' >"$W/before.db"
sign "$OLD" "$W/before.db"
cp "$W/before.db.sig" "$SRV/testing/stale.sig"
echo 2 >"$W/stale-left"
: >"$W/sig-asks"
check "a signature out of step with its database is downloaded again until they agree" bash -c "
    out=\$(env PATH='$W/bin:$PATH' FREEZE_REPO_URL='file://$SRV' FREEZE_KEYRING='$W/keyring.asc' FREEZE_TRUSTED_FPRS='$OLD $NEW' FREEZE_DELAY=0 FREEZE_TRIES=4 \
        bash '$FREEZE' '$W/out5' --without big testing 2>&1) &&
    grep -q 'testing, try 1 of 4: testing: $REPO_NAME.db and $REPO_NAME.db.sig do not verify together' <<<\"\$out\" &&
    grep -q 'testing, try 2 of 4:' <<<\"\$out\" && ! grep -q 'try 3 of 4' <<<\"\$out\" &&
    [[ \$(grep -c . '$W/sig-asks') == 3 ]] && cmp -s '$W/out5/testing/$REPO_NAME.db.sig' '$W/good.sig'"
echo 99 >"$W/stale-left"
: >"$W/sig-asks"
check "out of step on every try: a failure that says the channel is being published, after FREEZE_TRIES, nothing frozen" bash -c "
    out=\$(env PATH='$W/bin:$PATH' FREEZE_REPO_URL='file://$SRV' FREEZE_KEYRING='$W/keyring.asc' FREEZE_TRUSTED_FPRS='$OLD $NEW' FREEZE_DELAY=0 FREEZE_TRIES=3 \
        bash '$FREEZE' '$W/out6' --without big testing 2>&1) && exit 1
    grep -q 'freeze-repo: testing: no consistent copy in 3 tries (testing: $REPO_NAME.db and $REPO_NAME.db.sig do not verify together by a trusted key): the channel is being published right now' <<<\"\$out\" &&
    [[ \$(grep -c . '$W/sig-asks') == 3 && ! -e '$W/out6' ]]"
echo 0 >"$W/stale-left"
check "a bad call is refused" bash -c "! bash '$FREEZE' 2>/dev/null && ! bash '$FREEZE' '$W/x' --without 2>/dev/null && ! bash '$FREEZE' '$W/x' --without 'a b' 2>/dev/null && ! bash '$FREEZE' '$W/x' 'bad/channel' 2>/dev/null"

# ------------------------------------------------------------ e2e_repo_frozen
# shellcheck source=e2e/repo-frozen-lib.sh
source "$LIB"
mkdir -p "$W/root/etc"
printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n[e2e]\nServer = file:///srv/e2e\n' >"$W/root/etc/pacman.conf"
SIMURVAN_MACHINE=x86_64 SIMURVAN_REPO_LOCAL_CONF=/nonexistent SIMURVAN_PACMAN_LOCAL=$W/none \
    bash "$ROOT/packaging/pacman-repo.sh" "$W/root/etc/pacman.conf" >/dev/null
{ printf '\n'; SIMURVAN_MACHINE=x86_64 SIMURVAN_REPO_LOCAL_CONF=/nonexistent bash "$ROOT/packaging/pacman-repo.sh" --print-nonfree; } >>"$W/root/etc/pacman.conf"
C=$W/root/etc/pacman.conf
cp "$C" "$W/installed.conf"
chmod 640 "$C"
section() { sed -n "/^\\[$1\\]\$/,/^\\(\\[\\|#\\)/p" "$2" | grep '^Server' ; }
check "the stand-in is what pacman-repo.sh writes: [simurvan] on REPO_URL and every mirror, [simurvan-nonfree] on REPO_URL" bash -c "
    [[ \$(section '$REPO_NAME' '$C' | head -n1) == 'Server = $REPO_URL/$REPO_CHANNEL' ]] && (( \$(section '$REPO_NAME' '$C' | wc -l) >= 2 )) &&
    [[ \$(section '$NONFREE_NAME' '$C') == 'Server = $REPO_URL/$REPO_CHANNEL$NONFREE_SUFFIX' ]]
    $(declare -f section)"
check "e2e_repo_frozen moves the servers" e2e_repo_frozen "$C" "$ROOT/packaging/repo.conf"
check "[simurvan] has one server, the frozen channel" bash -c "$(declare -f section); [[ \$(section '$REPO_NAME' '$C') == 'Server = $E2E_REPO_FROZEN/$REPO_CHANNEL' ]]"
check "[simurvan-nonfree] has one server, its frozen channel" bash -c "$(declare -f section); [[ \$(section '$NONFREE_NAME' '$C') == 'Server = $E2E_REPO_FROZEN/$REPO_CHANNEL$NONFREE_SUFFIX' ]]"
check "every other line is as it was (SigLevel, Arch's Includes, another repository's server)" \
    cmp <(grep -v '^Server = ' "$W/installed.conf"; grep -x 'Server = file:///srv/e2e' "$W/installed.conf") <(grep -v '^Server = ' "$C"; grep -x 'Server = file:///srv/e2e' "$C")
no_host() { # no_host FILE: names none of repo.conf's hosts
    local h
    for h in $REPO_URL ${REPO_MIRRORS:-} ${CHANNEL_MIRRORS:-}; do
        ! grep -qF -- "$h" "$1" || { echo "still names $h"; return 1; }
    done
}
check "no live host is left in it" no_host "$C"
check "the file keeps its mode" test "$(stat -c %a "$C")" = 640
# e2e_repo_frozen_only, as iso-guest.sh calls it, with a stand-in
# pacman-conf: --repo NAME prints that section's Server and SigLevel lines.
cat >"$W/bin/pacman-conf" <<'PC'
#!/usr/bin/env bash
conf=/etc/pacman.conf repo=''
while (($#)); do
    case $1 in --config) conf=$2; shift 2 ;; --repo) repo=$2; shift 2 ;; *) shift ;; esac
done
grep -qx "\[$repo\]" "$conf" || { echo "error: repo $repo not found" >&2; exit 1; }
awk -v r="[$repo]" '/^\[/ { on = ($0 == r); next } on && /^(Server|SigLevel) = / { print }' "$conf"
PC
chmod +x "$W/bin/pacman-conf"
only() { PATH="$W/bin:$PATH" e2e_repo_frozen_only "$@"; }
check "e2e_repo_frozen_only: the moved file is the installer's but for [simurvan]'s one frozen server" only "$C" "$W/installed.conf" "$REPO_NAME" "$REPO_CHANNEL"
check "e2e_repo_frozen_only: [simurvan-nonfree] too, on its own channel" only "$C" "$W/installed.conf" "$NONFREE_NAME" "$REPO_CHANNEL$NONFREE_SUFFIX"
check "e2e_repo_frozen_only refuses the installer's file as it is (the live servers)" fails only "$W/installed.conf" "$W/installed.conf" "$REPO_NAME" "$REPO_CHANNEL"
tweak() { # tweak SED: a copy of the moved file, changed by SED
    sed "$1" "$C" >"$W/tweaked.conf"
}
tweak "/^\[$REPO_NAME\]\$/,/^#/s/^SigLevel = .*/SigLevel = Never/"
check "e2e_repo_frozen_only refuses signature levels that are not the installer's" fails only "$W/tweaked.conf" "$W/installed.conf" "$REPO_NAME" "$REPO_CHANNEL"
tweak "s|^\(Server = $E2E_REPO_FROZEN/$REPO_CHANNEL\)\$|\1\nServer = $REPO_URL/$REPO_CHANNEL|"
check "e2e_repo_frozen_only refuses a live server beside the frozen one" fails only "$W/tweaked.conf" "$W/installed.conf" "$REPO_NAME" "$REPO_CHANNEL"
tweak 's/^Architecture = auto$/Architecture = auto\nIgnorePkg = linux/'
check "e2e_repo_frozen_only refuses any other line changed" fails only "$W/tweaked.conf" "$W/installed.conf" "$REPO_NAME" "$REPO_CHANNEL"
cp "$C" "$W/moved.conf"
check "a file with nothing left to move is refused, unchanged" bash -c "source '$LIB'; ! e2e_repo_frozen '$C' '$ROOT/packaging/repo.conf' 2>/dev/null && cmp -s '$C' '$W/moved.conf'"
printf '[options]\n\n[simurvan]\nSigLevel = Required DatabaseRequired\nServer = %s/testing\nServer = %s/a/b\n' "$REPO_URL" "$REPO_URL" >"$W/odd.conf"
cp "$W/odd.conf" "$W/odd.before"
check "a server it cannot move (no channel after the host) is refused, the file unchanged" bash -c "source '$LIB'; ! e2e_repo_frozen '$W/odd.conf' '$ROOT/packaging/repo.conf' 2>/dev/null && cmp -s '$W/odd.conf' '$W/odd.before'"
check "no temporary file is left beside it" bash -c "[[ -z \$(find '$W/root/etc' '$W' -maxdepth 1 -name '*.e2e.*') ]]"

# ------------------------------------------------------------ no leak
cd "$ROOT" || exit 1
names='freeze-repo|repo-frozen-lib|E2E_REPO_FROZEN|e2e_repo_frozen|pacman\.conf\.installed'
check "nothing outside tests/, the ISO E2E workflow, CI (which runs this) and the changelog names the frozen copy or its tools" bash -c "
    bad=\$(git -c safe.directory='$ROOT' grep -lE '$names' -- . ':!tests/' ':!.github/workflows/iso-e2e.yml' ':!.github/workflows/ci.yml' ':!CHANGELOG.md'); [[ -z \$bad ]] || { echo \"\$bad\"; exit 1; }"
check "nothing that goes into the ISO, a package or an installed system names the runner's address (10.0.2.2)" bash -c "
    bad=\$(git -c safe.directory='$ROOT' grep -lF '10.0.2.2' -- iso installer packaging system crates config shell themes); [[ -z \$bad ]] || { echo \"\$bad\"; exit 1; }"
for key in REPO_URL CHANNEL_MIRRORS; do
    printf '%s=%s\n' "$key" "$E2E_REPO_FROZEN" >"$W/local-$key.conf"
    check "pacman-repo.sh refuses the frozen copy as $key, from the machine's own /etc/simurvan/repo.conf too" bash -c "
        out=\$(SIMURVAN_MACHINE=x86_64 SIMURVAN_REPO_LOCAL_CONF='$W/local-$key.conf' bash '$ROOT/packaging/pacman-repo.sh' --print 2>&1) && exit 1
        grep -qF 'repository URL is not https:// (or file:///): $E2E_REPO_FROZEN' <<<\"\$out\""
done
check "only the ISO E2E install job freezes the channels, before its test, into the pool the test reads; what it leaves out a hardware row alone installs" python3 - "$ROOT" <<'PY'
import glob, os, re, shlex, subprocess, sys, yaml
root = sys.argv[1]
os.chdir(root)
conf = subprocess.run(["bash", "-c", "source packaging/repo.conf; echo $NONFREE_PACKAGES"], capture_output=True, text=True).stdout.split()
plan = open("packaging/hardware-kernels/plan.sh").read()
recipes = re.search(r"^RECIPES=\(([^)]*)\)", plan, re.M).group(1).split()
hardware_only = set(conf) | set(recipes) | {r + "-headers" for r in recipes}
errors, where = [], []
for f in sorted(glob.glob(".github/workflows/*.yml")):
    for jn, j in (yaml.safe_load(open(f)).get("jobs") or {}).items():
        for i, s in enumerate(j.get("steps") or []):
            if "freeze-repo.sh" in (s.get("run") or ""):
                where.append((f, jn, i, s))
if [(f, jn) for f, jn, _, _ in where] != [(".github/workflows/iso-e2e.yml", "install")]:
    errors.append(f"freeze-repo.sh runs in {[(f, jn) for f, jn, _, _ in where]}, not in iso-e2e.yml's install job alone")
else:
    _, _, i, s = where[0]
    steps = yaml.safe_load(open(".github/workflows/iso-e2e.yml"))["jobs"]["install"]["steps"]
    test = next(k for k, t in enumerate(steps) if "tests/e2e/iso-x86_64.sh" in (t.get("run") or ""))
    argv = shlex.split(s["run"])
    if i > test:
        errors.append("the channels are frozen after the test starts")
    if argv[:3] != ["bash", "tests/e2e/freeze-repo.sh", "/tmp/pool/repo"]:
        errors.append(f"not frozen into /tmp/pool/repo: {argv[:3]}")
    if shlex.split(steps[test]["run"])[3] != "/tmp/pool":
        errors.append("the test's pool is not /tmp/pool")
    left = [argv[k + 1] for k, a in enumerate(argv) if a == "--without"]
    wrong = [n for n in left if n not in hardware_only]
    if wrong:
        errors.append(f"left out, though not a hardware row's alone: {wrong} (those: {sorted(hardware_only)})")
    if s.get("if"):
        errors.append("the freeze step has an if: it must run whenever the test does")
for e in errors:
    print(e)
sys.exit(1 if errors else 0)
PY
L=$ROOT/tests/e2e/iso-live.sh
check "iso-live.sh keeps the installer's pacman.conf, then moves the servers of the installed disk's only" bash -c "
    keep=\$(grep -n '^if ! cp -a /mnt/etc/pacman.conf /mnt/root/e2e/pacman.conf.installed; then\$' '$L' | cut -d: -f1)
    move=\$(grep -n '^if err=\$(e2e_repo_frozen /mnt/etc/pacman.conf /mnt/root/e2e/repo.conf 2>&1); then\$' '$L' | cut -d: -f1)
    [[ -n \$keep && -n \$move ]] && ((keep < move)) && [[ \$(grep -c 'e2e_repo_frozen ' '$L') == 1 ]]"
G2=$ROOT/tests/e2e/iso-guest.sh
# shellcheck disable=SC2016
check "iso-guest.sh holds the installer's copy to Server = \$REPO_URL/\$REPO_CHANNEL, signatures required" bash -c "
    grep -A1 '^    conf=\$(pacman-conf --config \"\$INSTALLED_CONF\" --repo \"\$REPO_NAME\" 2>&1)\$' '$G2' | grep -qxF '    grep -qxF \"Server = \$REPO_URL/\$REPO_CHANNEL\" <<<\"\$conf\" &&' &&
    grep -qx 'INSTALLED_CONF=/root/e2e/pacman.conf.installed' '$G2'"
check "iso-guest.sh checks the frozen copy is the only change, at the install and after the update" bash -c "[[ \$(grep -c '^    repo_frozen_only \"\$REPO_NAME\" \"\$REPO_CHANNEL\" &&\$' '$G2') == 2 ]]"
X=$ROOT/tests/e2e/iso-x86_64.sh
# shellcheck disable=SC2016
check "iso-x86_64.sh serves the frozen copy, refuses to run without it, and fails a run that missed it" bash -c "
    grep -qF 'cp -r -- \"\$POOL/repo\" \"\$WORK/www/repo\"' '$X' && grep -qF 'die \"no frozen \$REPO_CHANNEL channel in \$POOL/repo' '$X' &&
    grep -qF 'install -m644 \"\$HERE/repo-frozen-lib.sh\" \"\$WORK/www/guest/repo-frozen-lib.sh\"' '$X' &&
    grep -qF 'FAIL the installed system never read the frozen' '$X' && grep -qF 'FAIL the installed system asked for files the frozen copy does not have' '$X'"
check "the frozen copy is the runner's web server, where iso-x86_64.sh serves it" bash -c "
    grep -qx 'E2E_REPO_FROZEN=http://10.0.2.2:8000/repo' '$LIB' && grep -qF 'python3 -m http.server 8000' '$ROOT/tests/e2e/host-lib.sh'"

printf 'repo frozen: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
