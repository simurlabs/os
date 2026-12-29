#!/usr/bin/env bash
# Moving the repository to a new key (audit SH-5, ADR 0145): every piece
# takes more than one key, the keyring honours its revoked list, and a
# whole rotation works for a machine that follows it.
#
# - repo.conf and the committed keys agree: simurvan.asc holds exactly
#   REPO_TRUSTED_FPRS and REPO_REVOKED_FPRS, REPO_KEY_FPR is trusted and
#   REPO_SUBKEY_FPR is a signing subkey of it (one, or two while a new
#   subkey goes out ahead of the switch), release.asc holds exactly
#   RELEASE_PRIMARY_FPR with its signing subkey RELEASE_SUBKEY_FPR, the
#   release key is not in the pacman keyring, no RELEASE_KEY_FPR (the
#   test hook of release-iso.sh), and while REPO_KEY_STAGE=transition the
#   old key is still trusted;
# - simurvan-keyring's package() on this checkout ships exactly those
#   keys, trusted and revoked; with test keys, a revoked key is listed in
#   simurvan-revoked (and shipped, to be disabled) and not trusted, and a
#   key file or list that disagree stop the build;
# - check-keyring-package.sh takes the package this checkout builds and
#   refuses one with another key, another trusted or revoked list, another
#   install script or another file;
# - a rotation with test keys, through the rule pacman applies (every
#   signature on a file must be good and by a key the machine trusts,
#   lib/libalpm/signing.c `_alpm_check_pgp_helper`): the old key's machine
#   takes the transition keyring signed by the old key, but neither a file
#   signed by the new key nor one signed by both; with the transition
#   keyring it takes both keys' files; the revoking keyring (signed by the
#   new key) then makes it refuse the old key's;
# - key-transition.sh refuses once REPO_KEY_STAGE=new, and a keyring in
#   candidates whose .sig is by an expired key of the old key.
# Needs bash, gpg (gpgv when there), GNU tar, zstd and python3. pacman-key's own --populate is
# not run here (it needs a pacman install); tests/package_test.sh checks
# the installed keyring on a built system.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 15 <<<"$out")"
    fi
}
fails() { ! "$@"; }
W=$(mktemp -d)
cleanup() {
    local h
    for h in "$W"/g*; do gpgconf --homedir "$h" --kill all 2>/dev/null; done
    rm -rf -- "$W"
}
trap cleanup EXIT
K=$ROOT/packaging/simurvan-keyring
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
# A variable repo.conf lacks fails the checks that read it, not the run.
for v in REPO_TRUSTED_FPRS REPO_REVOKED_FPRS REPO_KEY_FPR REPO_SUBKEY_FPR REPO_OLD_KEY_FPR REPO_KEY_STAGE \
    REPO_TRANSITION_CHANNELS RELEASE_PRIMARY_FPR RELEASE_SUBKEY_FPR; do
    [[ -v $v ]] || declare "$v="
done

colons() { gpg --batch --with-colons --show-keys "$1" 2>/dev/null; }
primaries() { colons "$1" | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }' | sort; }
# signing_subkeys FILE PRIMARY: the usable signing subkeys of PRIMARY in FILE
signing_subkeys() {
    colons "$1" | awk -F: -v want="$2" '
        $1 == "pub" { cur = ""; p = 1; next }
        $1 == "fpr" && p { cur = $10; p = 0; next }
        $1 == "sub" { s = (cur == want && $2 !~ /[erdi]/ && $12 ~ /s/); next }
        $1 == "fpr" && s { print $10; s = 0 }'
}
words() { tr ' ' '\n' <<<"$1" | sed '/^$/d' | sort; }

# ------------------------------------------------------ the committed keys
check "simurvan.asc holds exactly REPO_TRUSTED_FPRS and REPO_REVOKED_FPRS" \
    test "$(primaries "$K/simurvan.asc")" = "$(words "$REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS")"
check "no key is both trusted and revoked" test -z "$(comm -12 <(words "$REPO_TRUSTED_FPRS") <(words "$REPO_REVOKED_FPRS"))"
check "REPO_KEY_FPR is trusted" grep -qx "$REPO_KEY_FPR" <(words "$REPO_TRUSTED_FPRS")
# subkey_ok FILE PRIMARY SUBKEY: SUBKEY is one of PRIMARY's usable signing
# subkeys in FILE. A second one is shipped while a new signing subkey
# goes out ahead of the switch (docs/KEY-ROTATION.md, "Replace a signing
# subkey"): the keyring holds both, CI signs with SUBKEY until the switch.
subkey_ok() { grep -qxF -- "$3" <(signing_subkeys "$1" "$2"); }
check "REPO_SUBKEY_FPR is one of REPO_KEY_FPR's signing subkeys" subkey_ok "$K/simurvan.asc" "$REPO_KEY_FPR" "$REPO_SUBKEY_FPR"
check "REPO_KEY_FPR has at most two signing subkeys (a replacement under way)" test "$(signing_subkeys "$K/simurvan.asc" "$REPO_KEY_FPR" | wc -l)" -le 2
check "REPO_KEY_FPR's primary only certifies" bash -c "gpg --batch --with-colons --show-keys '$K/simurvan.asc' 2>/dev/null | awk -F: '\$1 == \"pub\" { p = 1; c = \$12; next } p && \$1 == \"fpr\" { if (\$10 == \"$REPO_KEY_FPR\") { found = 1; ok = (c ~ /^c/ && c !~ /[se]/) } p = 0 } END { exit !(found && ok) }'"
check "release.asc holds exactly RELEASE_PRIMARY_FPR" test "$(primaries "$K/release.asc")" = "$RELEASE_PRIMARY_FPR"
check "RELEASE_SUBKEY_FPR is its signing subkey, its only one" test "$(signing_subkeys "$K/release.asc" "$RELEASE_PRIMARY_FPR")" = "$RELEASE_SUBKEY_FPR"
check "the release key is not one pacman trusts" fails grep -qx "$RELEASE_PRIMARY_FPR" <(words "$REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS")
check "repo.conf sets no RELEASE_KEY_FPR (release-iso.sh's test hook)" fails grep -Eq '^[[:space:]]*(export[[:space:]]+)?RELEASE_KEY_FPR=' "$ROOT/packaging/repo.conf"
check "REPO_KEY_STAGE is transition or new" grep -Eqx 'REPO_KEY_STAGE=(transition|new)' "$ROOT/packaging/repo.conf"
if [[ $REPO_KEY_STAGE == transition ]]; then
    check "during the transition the old key is trusted, not revoked, and is not the new one" bash -c "
        grep -qx '$REPO_OLD_KEY_FPR' <(tr ' ' '\n' <<<'$REPO_TRUSTED_FPRS') && [[ '$REPO_OLD_KEY_FPR' != '$REPO_KEY_FPR' ]]"
    check "... and it is a primary that signs (what PKG_SIGNING_KEY holds)" bash -c "gpg --batch --with-colons --show-keys '$K/simurvan.asc' 2>/dev/null | awk -F: '\$1 == \"pub\" { p = 1; c = \$12; next } p && \$1 == \"fpr\" { if (\$10 == \"$REPO_OLD_KEY_FPR\") { f = 1; ok = (c ~ /s/) } p = 0 } END { exit !(f && ok) }'"
    for ch in $REPO_TRANSITION_CHANNELS; do
        check "transition channel $ch is a channel publish-github.sh knows" grep -Eqx '(testing|stable|testing-aarch64|stable-aarch64)' <<<"$ch"
    done
fi

# package DIR: run PKGBUILD's package() on the tree DIR (DIR/simurvan-keyring
# and DIR/repo.conf), into DIR/pkg.
package() (
    # shellcheck source=../packaging/simurvan-keyring/PKGBUILD
    source "$1/simurvan-keyring/PKGBUILD"
    umask 022 # match makepkg
    rm -rf -- "$1/pkg"
    mkdir -p -- "$1/pkg"
    startdir=$1/simurvan-keyring pkgdir=$1/pkg package
)
KR=usr/share/pacman/keyrings

# This checkout, as it is.
T=$W/tree
mkdir -p "$T"
cp -r -- "$K" "$T/simurvan-keyring"
cp -- "$ROOT/packaging/repo.conf" "$ROOT/packaging/check-keyring-package.sh" "$T/"
check "package() builds on this checkout" package "$T"
check "simurvan-trusted is REPO_TRUSTED_FPRS, each FPR:4:" test "$(cat "$T/pkg/$KR/simurvan-trusted")" = "$(for f in $REPO_TRUSTED_FPRS; do printf '%s:4:\n' "$f"; done)"
check "simurvan-revoked is REPO_REVOKED_FPRS" test "$(cat "$T/pkg/$KR/simurvan-revoked")" = "$(for f in $REPO_REVOKED_FPRS; do printf '%s\n' "$f"; done)"
check "simurvan.gpg holds the trusted and revoked keys, and only those" test "$(primaries "$T/pkg/$KR/simurvan.gpg")" = "$(words "$REPO_TRUSTED_FPRS $REPO_REVOKED_FPRS")"
check "... not the release key" fails grep -qx "$RELEASE_PRIMARY_FPR" <(primaries "$T/pkg/$KR/simurvan.gpg")
check "simurvan.expires is the earliest of the trusted keys' signing" bash -c "
    want=never
    for f in $REPO_TRUSTED_FPRS; do
        e=\$(gpg --batch --with-colons --show-keys '$K/simurvan.asc' 2>/dev/null | awk -F: -v w=\"\$f\" '
            \$1 == \"pub\" { p = 1; ce = \$7; cs = (\$12 ~ /s/); next }
            p && \$1 == \"fpr\" { on = (\$10 == w); p = 0; if (on && cs) m = ce; next }
            on && \$1 == \"sub\" && \$12 ~ /s/ && \$7 + 0 > m + 0 { m = \$7 }
            END { print m }')
        [[ \$want == never || \$e -lt \$want ]] && want=\$e
    done
    [[ \$(cat '$T/pkg/$KR/simurvan.expires') == \"\$want\" ]]"

# A package file as makepkg lays it out, from DIR/pkg.
pack() { # pack DIR OUT [tar options]
    local d=$1/pkg out=$2 v
    v=$(bash -c '. "$1"; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$1/simurvan-keyring/PKGBUILD")
    printf 'pkgname = simurvan-keyring\npkgver = %s\narch = any\n' "$v" >"$d/.PKGINFO"
    printf 'format = 2\n' >"$d/.BUILDINFO"
    printf 'x\n' >"$d/.MTREE"
    cp -- "$1/simurvan-keyring/simurvan-keyring.install" "$d/.INSTALL"
    shift 2
    chmod 644 "$d"/.{PKGINFO,BUILDINFO,MTREE,INSTALL} || return
    tar -C "$d" --format=ustar --owner=root:0 --group=root:0 "$@" \
        -I zstd -cf "$out/simurvan-keyring-$v-any.pkg.tar.zst" .BUILDINFO .INSTALL .MTREE .PKGINFO usr || return
    printf '%s\n' "$out/simurvan-keyring-$v-any.pkg.tar.zst"
}
mkdir -p "$W/out"
PKG=$(pack "$T" "$W/out")
check "check-keyring-package.sh takes this checkout's keyring" bash "$T/check-keyring-package.sh" "$PKG"
# The package makepkg itself writes (plain ustar, root, 0644/0755) passes
# too. makepkg refuses root and is not on every runner, so this runs only
# where it can.
if ((EUID != 0)) && command -v makepkg >/dev/null && command -v fakeroot >/dev/null; then
    rm -rf -- "$W/mk" && mkdir -p "$W/mk/out" && cp -r -- "$T/simurvan-keyring" "$T/repo.conf" "$T/check-keyring-package.sh" "$W/mk/"
    check "check-keyring-package.sh takes the keyring makepkg builds" bash -c "
        cd '$W/mk/simurvan-keyring' &&
        PKGEXT=.pkg.tar.zst PKGDEST='$W/mk/out' SRCDEST='$W/mk/src' BUILDDIR='$W/mk/build' makepkg -f --nodeps --skipinteg >/dev/null 2>&1 &&
        bash '$W/mk/check-keyring-package.sh' '$W/mk/out/$(basename -- "$PKG")'"
else
    echo "skip: the keyring makepkg builds (needs makepkg and fakeroot, not root)"
fi
# tampered NAME CMD: a copy of the package's tree changed by CMD (run in
# the tree), packed again: refused.
tampered() {
    local n=$1 d=$W/t-$1 p
    shift
    rm -rf -- "$d" && cp -r -- "$T" "$d" && rm -rf -- "$d/pkg"
    package "$d" >/dev/null 2>&1 || return 1
    (cd -- "$d/pkg" && eval "$*") || return 1
    mkdir -p "$d/out"
    p=$(pack "$d" "$d/out") || return 1
    ! bash "$T/check-keyring-package.sh" "$p"
}
gpg_() { GNUPGHOME=$W/gx gpg --batch --quiet "$@" 2>/dev/null; }
mkdir -m700 "$W/gx"
gpg_ --passphrase '' --quick-gen-key 'Intruder <i@test.invalid>' ed25519 sign 1y
gpg_ --export >"$W/intruder.gpg"
check "... refuses one with another key in simurvan.gpg" tampered key "cat '$W/intruder.gpg' >>$KR/simurvan.gpg"
check "... refuses one that trusts another key" tampered trust "printf '%s:4:\n' $RELEASE_PRIMARY_FPR >>$KR/simurvan-trusted"
check "... refuses one that drops a trusted key" tampered drop "sed -i 1d $KR/simurvan-trusted"
check "... refuses one with another revoked list" tampered revoke "printf '%s\n' $REPO_KEY_FPR >$KR/simurvan-revoked"
check "... refuses one with another file" tampered extra "printf x >$KR/extra"
check "... refuses executable keyring data" tampered mode "chmod 755 $KR/simurvan.expires"
check "... refuses special permission bits" tampered special "chmod 4644 $KR/simurvan.expires"
check "... refuses a writable directory" tampered directory "chmod 777 $KR"
reject_archive() {
    local reason=$1 dir=$2 pkg message
    shift 2
    mkdir -p "$W/$dir" || return 1
    pkg=$(pack "$T" "$W/$dir" "$@") || return 1
    if message=$(bash "$T/check-keyring-package.sh" "$pkg" 2>&1); then return 1; fi
    [[ $message == *"$reason"* ]]
}
check "... refuses a non-root owner" reject_archive 'unexpected ownership' owner --owner=123
check "... refuses a whitespace-bearing member name" reject_archive 'unexpected member' name --transform='s/^\.BUILDINFO$/.BUILDINFO notes/'
check "... refuses archive extensions" reject_archive 'plain ustar' pax --format=pax
check "... refuses a group other than root" reject_archive 'unexpected ownership' group --group=123
check "... refuses a world-writable trusted list (#42)" tampered writable "chmod 666 $KR/simurvan-trusted"
# mangled NAME MODE REASON: this checkout's package with its tar stream
# changed by MODE (below), refused with REASON. The names are ones GNU tar
# -tv listed as the expected member (its last field) before #18.
mangled() {
    local d=$W/m-$1 out
    mkdir -p "$d" || return 1
    out=$d/$(basename -- "$PKG")
    zstd -dcq -- "$PKG" | python3 -c '
import io, sys, tarfile
mode, data = sys.argv[1], sys.stdin.buffer.read()
B, end = tarfile.BLOCKSIZE, 0
while data[end:end + B] != bytes(B):  # the end blocks follow the last member
    end += B + -(-tarfile.TarInfo.frombuf(data[end:end + B], "ascii", "strict").size // B) * B
def rebuild(edit):
    src, out = tarfile.open(fileobj=io.BytesIO(data)), io.BytesIO()
    with tarfile.open(fileobj=out, mode="w", format=tarfile.USTAR_FORMAT) as dst:
        for m in src.getmembers():
            edit(m)
            dst.addfile(m, src.extractfile(m) if m.isfile() else None)
    return out.getvalue()
def rename(old, new, mode=None):
    def edit(m):
        if m.name == old:
            m.name = new
            m.mode = m.mode if mode is None else mode
    return edit
if mode == "generator":   # a setuid systemd generator listed as .BUILDINFO
    out = rebuild(rename(".BUILDINFO", "usr/lib/systemd/system-generators/x .BUILDINFO", 0o4755))
elif mode == "newline":
    out = rebuild(rename(".MTREE", "x\n.MTREE"))
elif mode == "duplicate":  # a second .PKGINFO after the first
    first = data.index(b".PKGINFO\0")
    size = tarfile.TarInfo.frombuf(data[first:first + B], "ascii", "strict").size
    out = data[:end] + data[first:first + B + -(-size // B) * B] + data[end:]
elif mode == "noend":
    out = data[:end]
elif mode == "truncated":
    out = data[:end - B // 2]
elif mode == "trailing":
    out = data + b"x" * B
sys.stdout.buffer.write(out)
' "$2" | zstd -qf -o "$out" || return 1
    ! bash "$T/check-keyring-package.sh" "$out" >"$d/err" 2>&1 && grep -qF -- "$3" "$d/err"
}
check "... refuses a setuid generator named '... .BUILDINFO' (#18)" mangled generator generator 'unexpected member'
check "... refuses a member name with a newline (#18)" mangled newline newline 'unexpected member'
check "... refuses a repeated member" mangled duplicate duplicate 'unexpected member'
check "... refuses an archive without its end blocks" mangled noend noend 'invalid keyring archive'
check "... refuses truncated member data" mangled truncated truncated 'invalid keyring archive'
check "... refuses data after the end blocks" mangled trailing trailing 'invalid keyring archive'
check "... refuses one with an empty simurvan.expires" tampered expires ": >$KR/simurvan.expires"
check "... refuses one with another install script" bash -c "
    rm -rf '$W/t-inst' && mkdir -p '$W/t-inst/x' '$W/t-inst/o' && cd '$W/t-inst' &&
    umask 022 && tar -I zstd -xf '$PKG' -C x && echo 'echo hi' >>x/.INSTALL &&
    tar -C x --format=ustar --owner=root:0 --group=root:0 -I zstd -cf '$W/t-inst/o/$(basename -- "$PKG")' .BUILDINFO .INSTALL .MTREE .PKGINFO usr &&
    ! bash '$T/check-keyring-package.sh' '$W/t-inst/o/$(basename -- "$PKG")'"
check "... refuses another version's name" bash -c "cp '$PKG' '$W/out/simurvan-keyring-1-1-any.pkg.tar.zst' && ! bash '$T/check-keyring-package.sh' '$W/out/simurvan-keyring-1-1-any.pkg.tar.zst'"

# ---------------------------------------------- package() with test keys
G=$W/g1
mkdir -m700 "$G"
g() { GNUPGHOME=$G gpg --batch --quiet "$@" 2>/dev/null; }
fpr_of() { g --with-colons --list-keys "$1" | awk -F: '$1 == "fpr" { print $10; exit }'; }
g --passphrase '' --quick-gen-key 'Old <old@test.invalid>' ed25519 sign 2y
OLD=$(fpr_of old@test.invalid)
g --passphrase '' --quick-gen-key 'New <new@test.invalid>' ed25519 cert 5y
NEW=$(fpr_of new@test.invalid)
g --passphrase '' --quick-add-key "$NEW" ed25519 sign 2y
check "the test keys were made" test -n "$OLD" -a -n "$NEW"

# ring NAME TRUSTED REVOKED [KEYS...]: a tree whose simurvan.asc holds
# KEYS (default: TRUSTED and REVOKED), packaged into $W/NAME/pkg.
ring() {
    local d=$W/$1 t=$2 r=$3
    shift 3
    rm -rf -- "$d" && mkdir -p -- "$d/simurvan-keyring"
    cp -- "$K/PKGBUILD" "$K/simurvan-keyring.install" "$d/simurvan-keyring/"
    # shellcheck disable=SC2048,SC2086  # one word per fingerprint
    g --armor --export ${*:-$t $r} >"$d/simurvan-keyring/simurvan.asc"
    printf 'REPO_TRUSTED_FPRS="%s"\nREPO_REVOKED_FPRS="%s"\n' "$t" "$r" >"$d/repo.conf"
    package "$d"
}
check "a keyring trusting two keys builds" ring two "$NEW $OLD" ""
check "... and trusts both" test "$(cat "$W/two/pkg/$KR/simurvan-trusted")" = "$(printf '%s:4:\n%s:4:\n' "$NEW" "$OLD")"
check "a keyring revoking the old key builds" ring rev "$NEW" "$OLD"
check "... lists it in simurvan-revoked" test "$(cat "$W/rev/pkg/$KR/simurvan-revoked")" = "$OLD"
check "... and not in simurvan-trusted" test "$(cat "$W/rev/pkg/$KR/simurvan-trusted")" = "$NEW:4:"
check "... and ships it, for pacman-key --populate to disable" grep -qx "$OLD" <(primaries "$W/rev/pkg/$KR/simurvan.gpg")
check "simurvan.expires of the revoking keyring is the new key's signing subkey's" bash -c "
    [[ \$(cat '$W/rev/pkg/$KR/simurvan.expires') == \$(GNUPGHOME='$G' gpg --batch --with-colons --list-keys '$NEW' 2>/dev/null | awk -F: '\$1 == \"sub\" { print \$7; exit }') ]]"
check "a key both trusted and revoked stops the build" fails ring both "$NEW $OLD" "$OLD" "$NEW" "$OLD"
check "a key file with a key repo.conf does not name stops the build" fails ring more "$NEW" "" "$NEW" "$OLD"
check "a key file without a key repo.conf names stops the build" fails ring less "$NEW $OLD" "" "$NEW"
check "no trusted key stops the build" fails ring none "" "$OLD" "$OLD"
check "a word that is not a fingerprint stops the build" fails ring junk "$NEW nope" "" "$NEW"
ring one "$OLD" "" >/dev/null 2>&1

# ------------------------------------------------- a rotation, as pacman
# A machine: the keyring files it has installed (MACHINE/simurvan-*).
install_ring() { rm -rf -- "$W/m-$1" && mkdir -p -- "$W/m-$1" && cp -- "$W/$2/pkg/$KR"/* "$W/m-$1/"; }
# accepts MACHINE SIG FILE: pacman's rule. Every signature in SIG is good
# and by a primary key the machine trusts and has not revoked; one is
# enough only when it is the only one.
accepts() {
    local m=$W/m-$1 status n good f
    if command -v gpgv >/dev/null; then
        status=$(gpgv --status-fd 1 --keyring "$m/simurvan.gpg" "$2" "$3" 2>/dev/null)
    else
        # The same with gpg: the machine's keyring alone, its trust left to
        # the check below.
        install -d -m700 "$W/gv"
        status=$(GNUPGHOME=$W/gv gpg --batch --no-default-keyring --keyring "$m/simurvan.gpg" --trust-model always \
            --status-fd 1 --verify "$2" "$3" 2>/dev/null)
    fi
    n=$(grep -c '^\[GNUPG:\] NEWSIG' <<<"$status")
    good=0
    while read -r f; do
        [[ -n $f ]] || continue
        grep -qx "$f:4:" "$m/simurvan-trusted" || return 1
        ! grep -qx "$f" "$m/simurvan-revoked" || return 1
        good=$((good + 1))
    done < <(awk '$2 == "VALIDSIG" { print ($12 != "" ? $12 : $3) }' <<<"$status")
    ((n > 0 && good == n))
}
sign() { g --yes --local-user "$1" --detach-sign --output "$3" "$2"; }
echo transition-keyring >"$W/keyring-2.pkg"
echo revoking-keyring >"$W/keyring-3.pkg"
echo a-package >"$W/pkg"
echo a-database >"$W/db"
sign "$OLD" "$W/keyring-2.pkg" "$W/keyring-2.pkg.sig"
sign "$OLD" "$W/db" "$W/db.old.sig"
sign "$NEW" "$W/pkg" "$W/pkg.new.sig"
sign "$OLD" "$W/pkg" "$W/pkg.old.sig"
g --yes --local-user "$OLD" --local-user "$NEW" --detach-sign --output "$W/db.both.sig" "$W/db"
sign "$NEW" "$W/keyring-3.pkg" "$W/keyring-3.pkg.sig"
check "the double signature holds two signatures" test "$(gpg --batch --list-packets "$W/db.both.sig" 2>/dev/null | grep -c '^:signature packet:')" = 2

install_ring a one
check "a machine that trusts the old key takes the transition keyring signed by it" accepts a "$W/keyring-2.pkg.sig" "$W/keyring-2.pkg"
check "... and a database the old key signed" accepts a "$W/db.old.sig" "$W/db"
check "... but not a package the new key signed (why the transition comes first)" fails accepts a "$W/pkg.new.sig" "$W/pkg"
check "... nor a database both keys signed (why the old key signs alone)" fails accepts a "$W/db.both.sig" "$W/db"
install_ring a two
check "with the transition keyring it takes the new key's packages" accepts a "$W/pkg.new.sig" "$W/pkg"
check "... and still the old key's" accepts a "$W/pkg.old.sig" "$W/pkg"
check "... and the revoking keyring, signed by the new key" accepts a "$W/keyring-3.pkg.sig" "$W/keyring-3.pkg"
install_ring a rev
check "with the revoking keyring it refuses the old key's packages" fails accepts a "$W/pkg.old.sig" "$W/pkg"
check "... and takes the new key's" accepts a "$W/pkg.new.sig" "$W/pkg"
install_ring b one
check "a machine that missed the transition cannot take the revoking keyring" fails accepts b "$W/keyring-3.pkg.sig" "$W/keyring-3.pkg"
check "... but takes the transition keyring by hand (pacman -U from candidates)" accepts b "$W/keyring-2.pkg.sig" "$W/keyring-2.pkg"

# ------------------------------------------------------ key-transition.sh
mkdir -p "$W/kt/channels"
cp -- "$ROOT/packaging/key-transition.sh" "$ROOT/packaging/signature.sh" "$W/kt/"
sed 's/^REPO_KEY_STAGE=.*/REPO_KEY_STAGE=new/' "$ROOT/packaging/repo.conf" >"$W/kt/repo.conf"
check "key-transition.sh refuses once REPO_KEY_STAGE=new" bash -c "! GH_TOKEN=x bash '$W/kt/key-transition.sh' '$PKG' 2>'$W/kt.err' && grep -q 'the transition is over' '$W/kt.err'"
sed 's/^REPO_TRUSTED_FPRS=.*/REPO_TRUSTED_FPRS="'"$REPO_KEY_FPR"'"/; s/^REPO_KEY_STAGE=.*/REPO_KEY_STAGE=transition/' "$ROOT/packaging/repo.conf" >"$W/kt/repo.conf"
check "... and when the keyring does not trust the old key" bash -c "! GH_TOKEN=x bash '$W/kt/key-transition.sh' '$PKG' 2>'$W/kt.err' && grep -q 'must trust both' '$W/kt.err'"
sed 's/^REPO_KEY_STAGE=.*/REPO_KEY_STAGE=transition/' "$ROOT/packaging/repo.conf" >"$W/kt/repo.conf"
check "... and without the old key's secret" bash -c "! GNUPGHOME='$W/gx' GH_TOKEN=x bash '$W/kt/key-transition.sh' '$PKG' 2>'$W/kt.err' && grep -q 'secret half of $REPO_OLD_KEY_FPR is not in the gpg keyring' '$W/kt.err'"
# A keyring in candidates (an earlier run's) whose .sig is by a key of
# the old key that has expired: gpg exits 0 and prints VALIDSIG naming the
# old key for it, pacman refuses it, and so does key-transition.sh
# (packaging/signature.sh, audit RV-CI-6). Test keys: an old one made in
# 2020 with a signing subkey valid for a day then (the old key itself
# still signs, so its keyring builds), and a new one.
GX=$W/g-exp
mkdir -m700 "$GX"
gx() { GNUPGHOME=$GX gpg --batch --quiet "$@" 2>/dev/null; }
gx --faked-system-time 20200101T000000 --passphrase '' --quick-gen-key 'Old <oe@test.invalid>' ed25519 sign 20y
XOLD=$(gx --with-colons --list-keys oe@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
gx --faked-system-time 20200101T000100 --passphrase '' --quick-add-key "$XOLD" ed25519 sign 1d
XSUB=$(gx --with-colons --list-keys "$XOLD" | awk -F: '$1 == "sub" { s = 1; next } s && $1 == "fpr" { print $10; exit }')
gx --passphrase '' --quick-gen-key 'New <ne@test.invalid>' ed25519 sign 1y
XNEW=$(gx --with-colons --list-keys ne@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
X=$W/kt-exp
rm -rf -- "$X" && mkdir -p -- "$X/simurvan-keyring" "$X/repo/candidates"
cp -- "$K/PKGBUILD" "$K/simurvan-keyring.install" "$X/simurvan-keyring/"
cp -- "$ROOT/packaging/key-transition.sh" "$ROOT/packaging/signature.sh" "$ROOT/packaging/check-keyring-package.sh" "$X/"
gx --armor --export "$XOLD" "$XNEW" >"$X/simurvan-keyring/simurvan.asc"
sed "s/^REPO_TRUSTED_FPRS=.*/REPO_TRUSTED_FPRS=\"$XOLD $XNEW\"/; s/^REPO_REVOKED_FPRS=.*/REPO_REVOKED_FPRS=\"\"/;
     s/^REPO_KEY_FPR=.*/REPO_KEY_FPR=$XNEW/; s/^REPO_OLD_KEY_FPR=.*/REPO_OLD_KEY_FPR=$XOLD/;
     s/^REPO_KEY_STAGE=.*/REPO_KEY_STAGE=transition/" "$ROOT/packaging/repo.conf" >"$X/repo.conf"
package "$X" >/dev/null 2>&1
XPKG=$(pack "$X" "$X/repo/candidates")
gx --faked-system-time 20200101T120000 --yes --local-user "$XSUB!" --detach-sign --output "$XPKG.sig" "$XPKG"
check "the old test key, its expired subkey's signature and its keyring were made" bash -c "
    test -n '$XOLD' -a -n '$XSUB' -a -n '$XNEW' -a -s '$XPKG.sig' && bash '$X/check-keyring-package.sh' '$XPKG' >/dev/null &&
    GNUPGHOME='$GX' gpg --batch --status-fd 1 --verify '$XPKG.sig' '$XPKG' 2>/dev/null | grep -q '^\[GNUPG:\] EXPKEYSIG'"
check "key-transition.sh refuses candidates' keyring signed by a key of the old key that has expired" bash -c "
    ! GNUPGHOME='$GX' GH_TOKEN=x PUBLISH_REPO_URL='file://$X/repo' bash '$X/key-transition.sh' '$XPKG' >'$W/kt-exp.out' 2>&1 &&
    grep -q 'is not one signature by $XOLD' '$W/kt-exp.out' && ! grep -q '==> candidates:' '$W/kt-exp.out'"

# A new signing subkey goes out in two steps (docs/KEY-ROTATION.md): step 1
# commits a simurvan.asc with the new subkey's public half beside the old
# one, REPO_SUBKEY_FPR still the old; step 3 names the new one. Both
# checkouts pass the committed-key rule above; a REPO_SUBKEY_FPR the
# committed keys do not hold does not. (publish-github.sh refuses a
# switch before machines hold the subkey: tests/publish_github_test.sh.)
SG=$W/g-sub
mkdir -m700 "$SG"
sg() { GNUPGHOME=$SG gpg --batch --quiet "$@" 2>/dev/null; }
sg --passphrase '' --quick-gen-key 'Repo <repo@test.invalid>' ed25519 cert never
SP=$(sg --with-colons --list-keys repo@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
sg --passphrase '' --quick-add-key "$SP" ed25519 sign never
sg --armor --export "$SP" >"$W/one-sub.asc"
sg --passphrase '' --quick-add-key "$SP" ed25519 sign never
sg --armor --export "$SP" >"$W/two-subs.asc"
mapfile -t SS < <(signing_subkeys "$W/two-subs.asc" "$SP")
check "the test key has two signing subkeys" test "${#SS[@]}" = 2
check "before the replacement: the one subkey" subkey_ok "$W/one-sub.asc" "$SP" "${SS[0]}"
check "step 1: both subkeys shipped, the old one still REPO_SUBKEY_FPR" subkey_ok "$W/two-subs.asc" "$SP" "${SS[0]}"
check "step 3: REPO_SUBKEY_FPR names the new one" subkey_ok "$W/two-subs.asc" "$SP" "${SS[1]}"
check "a REPO_SUBKEY_FPR the committed keys do not ship is refused" fails subkey_ok "$W/one-sub.asc" "$SP" "${SS[1]}"
check "docs/KEY-ROTATION.md gives the two steps" bash -c "grep -q '^## Replace a signing subkey (two steps)' '$ROOT/docs/KEY-ROTATION.md' && grep -q 'NO_PUBKEY' '$ROOT/docs/KEY-ROTATION.md'"

# SECURITY.md gives every fingerprint repo.conf names, so a reader can
# check an ISO or a package against a published key (audit RX-CI-17).
for f in "$RELEASE_PRIMARY_FPR" "$RELEASE_SUBKEY_FPR" "$REPO_KEY_FPR" "$REPO_SUBKEY_FPR" "$REPO_OLD_KEY_FPR"; do
    check "SECURITY.md gives $f" grep -qF -- "\`$f\`" "$ROOT/SECURITY.md"
done
check "SECURITY.md points to how to check the ISO and to the key change" bash -c "grep -qF docs/INSTALL.md '$ROOT/SECURITY.md' && grep -qF docs/KEY-ROTATION.md '$ROOT/SECURITY.md'"

printf 'key rotation: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
