#!/usr/bin/env bash
# Signed ISO releases (ADR 0025 decision 2, packaging/release-iso.sh) with a
# test key standing in for the repository key and a local stand-in for
# GitHub's release API (tests/fixtures/github_releases_mock.py). A signed
# ISO verifies; a changed byte, a wrong .sha256, another key, a missing
# signature, a medium manifest signed by a throwaway key, an ISO signed by
# a key that has since expired or been revoked, and a .sig with two
# signatures are refused.
# Publishing attaches the ISO, then .sha256, then .sig; a second run changes
# nothing; a release that already holds other bytes under a name is never
# replaced; a failed or changed upload is caught. Needs xorriso, bsdtar,
# gpg, gpgv, python3, curl, jq; writes only to a temporary directory.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
REL=$ROOT/packaging/release-iso.sh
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
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; for k in release other expired revoked; do gpgconf --homedir "$work/$k-gnupg" --kill all 2>/dev/null; done; rm -rf -- "$work"' EXIT

# Two keys: "release" stands in for the repository key, "other" is anyone.
for k in release other; do
    install -d -m700 "$work/$k-gnupg"
    GNUPGHOME=$work/$k-gnupg gpg --batch --quiet --passphrase '' \
        --quick-generate-key "Simurvan test ($k)" ed25519 sign never 2>/dev/null
    fpr=$(GNUPGHOME=$work/$k-gnupg gpg --batch --with-colons --list-secret-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    printf -v "FPR_$k" '%s' "$fpr"
    GNUPGHOME=$work/$k-gnupg gpg --batch --armor --export "$fpr" >"$work/$k.asc" 2>/dev/null
done
# shellcheck disable=SC2154 # set by printf -v above
export RELEASE_KEYFILE=$work/release.asc RELEASE_KEY_FPR=$FPR_release
cat "$work/release.asc" "$work/other.asc" >"$work/both.asc"

# mkiso <out> <key> [<compression>|none] [changed]: an ISO whose medium
# manifest is signed by <key>, built with <compression> (iso/build.sh's
# simurvan/build-profile, ADR 0037; default release; none: no profile);
# changed: the profile is changed after the manifest was made.
mkiso() {
    local out=$1 key=$2 comp=${3:-release} t
    t=$(mktemp -d "$work/tree.XXXXXX")
    mkdir -p "$t/arch/x86_64" "$t/simurvan"
    head -c 200000 /dev/urandom >"$t/arch/x86_64/airootfs.sfs"
    [[ $comp == none ]] || printf 'compression=%s\nlive-root=xz\nimage=zstd-19\n' "$comp" >"$t/simurvan/build-profile"
    (cd "$t" && find . -type f ! -name 'medium.sha256*' -printf '%P\n' | LC_ALL=C sort | xargs sha256sum) >"$t/simurvan/medium.sha256"
    GNUPGHOME=$work/$key-gnupg gpg --batch --quiet --detach-sign \
        --output "$t/simurvan/medium.sha256.sig" "$t/simurvan/medium.sha256"
    [[ ${4:-} == changed ]] && printf 'compression=release\nlive-root=xz\nimage=zstd-19\n\n' >"$t/simurvan/build-profile"
    xorriso -as mkisofs -iso-level 3 -rational-rock -volid SIMURVAN_TEST -output "$out" "$t" >/dev/null 2>&1
}

D=$work/out
mkdir -p "$D"
ISO=$D/simurvan-2026.12.01-x86_64.iso
mkiso "$ISO" release
sign() { GNUPGHOME=$work/$1-gnupg bash "$REL" sign "$2"; }

check "sign with the release key" sign release "$ISO"
check "it wrote .sha256 and .sig" test -s "$ISO.sha256" -a -s "$ISO.sig"
check ".sha256 is sha256sum's own line" bash -c "cd '$D' && sha256sum -c --strict '$(basename "$ISO").sha256'"
check "verify" bash "$REL" verify "$ISO"
check "gpg itself accepts the signature" bash -c "GNUPGHOME='$work/release-gnupg' gpg --batch --verify '$ISO.sig' '$ISO'"

# copy <name>: a fresh directory holding the signed ISO and its two files.
n=0
copy() {
    n=$((n + 1))
    local d=$work/case-$n
    mkdir -p "$d" && cp "$ISO" "$ISO.sha256" "$ISO.sig" "$d/"
    printf '%s/%s\n' "$d" "$(basename "$ISO")"
}

c=$(copy)
python3 -c "import sys; p=sys.argv[1]; d=bytearray(open(p,'rb').read()); d[40000]^=1; open(p,'wb').write(d)" "$c"
refuse "a changed byte of the ISO" 'SHA-256 .* not the' bash "$REL" verify "$c"
c=$(copy)
python3 -c "import sys; p=sys.argv[1]; d=bytearray(open(p,'rb').read()); d[40000]^=1; open(p,'wb').write(d)" "$c"
(cd "$(dirname "$c")" && sha256sum "$(basename "$c")" >"$(basename "$c").sha256")
refuse "a changed ISO with a matching .sha256" '\.sig: not a valid signature' bash "$REL" verify "$c"
c=$(copy)
sed -i 's/  simurvan-/  other-/' "$c.sha256"
refuse ".sha256 naming another file" 'not .<sha256>  simurvan-' bash "$REL" verify "$c"
c=$(copy)
printf '%s\n' "$(cat "$c.sha256")" "$(cat "$c.sha256")" >"$c.sha256"
refuse ".sha256 with two lines" 'not exactly one line' bash "$REL" verify "$c"
c=$(copy)
rm "$c.sig"
refuse "no signature" 'signature is missing' bash "$REL" verify "$c"
c=$(copy)
GNUPGHOME=$work/other-gnupg gpg --batch --quiet --yes --detach-sign --output "$c.sig" "$c"
refuse "signed by another key" '\.sig: not a valid signature' bash "$REL" verify "$c"
refuse "trusting another key file than the one named" 'holds .* but repo.conf names' \
    env RELEASE_KEYFILE="$work/other.asc" bash "$REL" verify "$ISO"
refuse "a key file with a second key" 'exactly one key' env RELEASE_KEYFILE="$work/both.asc" bash "$REL" verify "$ISO"
refuse "a key file without the fingerprint" 'go together' env -u RELEASE_KEY_FPR bash "$REL" verify "$ISO"

# An ISO and its medium manifest signed by a key while it could sign,
# verified once that key has expired or is revoked (audit RV-CI-6): gpgv
# still exits 0 and says VALIDSIG for both, and verify refuses them, as
# the installer's medium check (ADR 0146) and pacman do. Each key's file
# stands in for the release key's. The expired key is made and used on
# 2020-01-01 (faked-system-time) for one day; the revoked one gets its own
# revocation certificate after it signed.
install -d -m700 "$work/expired-gnupg" "$work/revoked-gnupg"
echo 'faked-system-time 20200101T120000!' >"$work/expired-gnupg/gpg.conf"
for k in expired revoked; do
    GNUPGHOME=$work/$k-gnupg gpg --batch --quiet --passphrase '' \
        --quick-generate-key "Simurvan test ($k)" ed25519 sign "$([[ $k == expired ]] && echo 1d || echo never)" 2>/dev/null
    fpr=$(GNUPGHOME=$work/$k-gnupg gpg --batch --with-colons --list-secret-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    printf -v "FPR_$k" '%s' "$fpr"
    mkdir -p "$work/$k"
    mkiso "$work/$k/simurvan-2026.12.01-x86_64.iso" "$k" 2>/dev/null
    GNUPGHOME=$work/$k-gnupg gpg --batch --quiet --detach-sign --output "$work/$k/simurvan-2026.12.01-x86_64.iso.sig" "$work/$k/simurvan-2026.12.01-x86_64.iso" 2>/dev/null
    (cd "$work/$k" && sha256sum simurvan-2026.12.01-x86_64.iso >simurvan-2026.12.01-x86_64.iso.sha256)
done
rm "$work/expired-gnupg/gpg.conf"
# shellcheck disable=SC2154 # set by printf -v above
{
    sed 's/^:-----/-----/' "$work/revoked-gnupg/openpgp-revocs.d/$FPR_revoked.rev" | GNUPGHOME=$work/revoked-gnupg gpg --batch --quiet --import 2>/dev/null
    for k in expired revoked; do GNUPGHOME=$work/$k-gnupg gpg --batch --armor --export >"$work/$k.asc" 2>/dev/null; done
    check "gpgv itself takes the expired key's signature (exit 0, VALIDSIG)" bash -c "gpg --dearmor <'$work/expired.asc' >'$work/expired.gpg' && gpgv --status-fd 1 --keyring '$work/expired.gpg' '$work/expired/simurvan-2026.12.01-x86_64.iso.sig' '$work/expired/simurvan-2026.12.01-x86_64.iso' 2>/dev/null | grep -q '^\[GNUPG:\] EXPKEYSIG'"
    check "... and the revoked key's (exit 0, VALIDSIG)" bash -c "gpg --dearmor <'$work/revoked.asc' >'$work/revoked.gpg' && gpgv --status-fd 1 --keyring '$work/revoked.gpg' '$work/revoked/simurvan-2026.12.01-x86_64.iso.sig' '$work/revoked/simurvan-2026.12.01-x86_64.iso' 2>/dev/null | grep -q '^\[GNUPG:\] REVKEYSIG'"
    refuse "an ISO signed by a key that has expired" 'iso\.sig: a signature by a key that has expired \(EXPKEYSIG\)' \
        env RELEASE_KEYFILE="$work/expired.asc" RELEASE_KEY_FPR="$FPR_expired" bash "$REL" verify "$work/expired/simurvan-2026.12.01-x86_64.iso"
    refuse "an ISO signed by a key that is revoked" 'iso\.sig: a signature by a key that is revoked \(REVKEYSIG\)' \
        env RELEASE_KEYFILE="$work/revoked.asc" RELEASE_KEY_FPR="$FPR_revoked" bash "$REL" verify "$work/revoked/simurvan-2026.12.01-x86_64.iso"
}
# A .sig holding the release key's good signature twice: gpgv exits 0,
# and the release is signed once (ADR 0025), as the medium check wants.
c=$(copy)
GNUPGHOME=$work/release-gnupg gpg --batch --quiet --detach-sign --output "$work/second.sig" "$c"
cat "$work/second.sig" >>"$c.sig"
refuse "a .sig with two signatures" 'iso\.sig: more than one signature' bash "$REL" verify "$c"

# The ISO's own medium manifest must be signed by the release key too.
T2=$work/throwaway
mkdir -p "$T2"
mkiso "$T2/simurvan-2026.12.01-x86_64.iso" other
refuse "signing an ISO whose medium trusts a throwaway key" 'medium.sha256: not a valid signature' \
    sign release "$T2/simurvan-2026.12.01-x86_64.iso"
T3=$work/nomanifest
mkdir -p "$T3/tree/arch" "$T3/tree/simurvan"
printf x >"$T3/tree/arch/x"
printf 'compression=release\n' >"$T3/tree/simurvan/build-profile"
xorriso -as mkisofs -rational-rock -output "$T3/simurvan-2026.12.01-x86_64.iso" "$T3/tree" >/dev/null 2>&1
refuse "an ISO without a medium manifest" 'no simurvan/medium.sha256' sign release "$T3/simurvan-2026.12.01-x86_64.iso"
# Only a release build is signed (ADR 0037), and nothing is written for
# any other.
for c in fast none release:changed; do
    T4=$work/profile-${c%%:*}-${c#*:}
    mkdir -p "$T4"
    mkiso "$T4/simurvan-2026.12.01-x86_64.iso" release "${c%%:*}" "${c#*:}"
    case $c in
        fast) pat='a fast build .* only a release build is signed' ;;
        none) pat='no simurvan/build-profile inside' ;;
        *) pat='build-profile is not the one its signed simurvan/medium.sha256 names' ;;
    esac
    refuse "signing an ISO with build profile $c" "$pat" sign release "$T4/simurvan-2026.12.01-x86_64.iso"
done
check "a fast build was left unsigned" test ! -e "$work/profile-fast-fast/simurvan-2026.12.01-x86_64.iso.sig"
check "the signed ISO's manifest names its build profile" \
    bash -c "bsdtar -xOf '$ISO' simurvan/medium.sha256 | grep -q '  simurvan/build-profile\$'"
cp "$ISO" "$work/other-name.iso"
refuse "a file not named as iso/build.sh names ISOs" 'not an ISO name' sign release "$work/other-name.iso"
refuse "signing without the release key's secret half" 'secret half' sign other "$ISO"
check "the refused signing left the good files alone" bash "$REL" verify "$ISO"

# --- publishing ------------------------------------------------------------
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
mkdir -p "$work/gh"
python3 "$ROOT/tests/fixtures/github_releases_mock.py" "$port" "$work/gh" &
srv=$!
for _ in $(seq 50); do curl -fs -o /dev/null -H 'Authorization: Bearer test-token' "http://127.0.0.1:$port/repos/o/r/releases" && break; sleep 0.1; done
export GH_TOKEN=test-token PUBLISH_API=http://127.0.0.1:$port PUBLISH_UPLOADS=http://127.0.0.1:$port
publish() { bash "$REL" publish simurlabs/os "$@"; }
state() { jq -r "$1" "$work/gh/state.json"; }
B=$(basename "$ISO")

refuse "a tag that is not vX.Y.Z" 'not a release tag' publish latest "$ISO"
u=$(copy)
rm "$u.sig"
refuse "an unsigned ISO is never published" 'signature is missing' publish v0.1.0 "$u"
check "nothing reached GitHub for a refused ISO" test ! -e "$work/gh/state.json"

check "publish v0.1.0" publish v0.1.0 "$ISO"
check "the ISO first, the signature last" test "$(state '[.releases[0].assets[].name] | join(" ")')" = "$B $B.sha256 $B.sig"
check "a 0.x release is a pre-release" test "$(state '.releases[0].prerelease')" = true
check "GitHub holds the ISO's bytes" test "$(state '.releases[0].assets[0].digest')" = "sha256:$(sha256sum "$ISO" | cut -d' ' -f1)"
before=$(cat "$work/gh/state.json")
check "a second run" publish v0.1.0 "$ISO"
check "a second run changes nothing" test "$(cat "$work/gh/state.json")" = "$before"

# Another ISO under the same name on the same release: never replaced.
O=$work/other-iso
mkdir -p "$O"
mkiso "$O/$B" release
sign release "$O/$B" >/dev/null 2>&1
refuse "another ISO under a published name" 'never replaced' publish v0.1.0 "$O/$B"
check "the published release is unchanged" test "$(cat "$work/gh/state.json")" = "$before"

# A failed upload: nothing broken stays, and the next run finishes.
printf 'fail-upload %s.sha256\n' "$B" >"$work/gh/faults"
refuse "a failed upload stops publishing" 'uploading .*\.sha256 failed' publish v0.2.0 "$ISO"
check "only the ISO is on v0.2.0 after the failure" test "$(state '[.releases[] | select(.tag_name == "v0.2.0") | .assets[].name] | join(" ")')" = "$B"
check "the next run finishes v0.2.0" publish v0.2.0 "$ISO"
check "v0.2.0 is complete" test "$(state '[.releases[] | select(.tag_name == "v0.2.0") | .assets[].name] | join(" ")')" = "$B $B.sha256 $B.sig"
# A signature that fails to upload leaves a draft, never a public release
# offering an ISO without its signature; the next run finishes the draft
# and only then makes it public (audit RX-CI-10).
for _ in 1 2 3 4; do printf 'fail-upload %s.sig\n' "$B"; done >"$work/gh/faults"
refuse "a failed signature upload stops publishing" 'uploading .*\.sig failed' publish v0.6.0 "$ISO"
: >"$work/gh/faults"
check "the half-published v0.6.0 is a draft" test "$(state '[.releases[] | select(.tag_name == "v0.6.0") | .draft] | join(" ")')" = true
check "a client cannot download its ISO" bash -c "! curl -fsS -o /dev/null http://127.0.0.1:$port/download/v0.6.0/$B"
check "the next run finishes v0.6.0" publish v0.6.0 "$ISO"
check "v0.6.0 is one public release with all three files" test "$(state '[.releases[] | select(.tag_name == "v0.6.0") | "\(.draft) \([.assets[].name] | join(" "))"] | join(";")')" = "false $B $B.sha256 $B.sig"
check "a 1.x release is not a pre-release" publish v1.0.0 "$ISO"
check "v1.0.0 is not a pre-release" test "$(state '.releases[] | select(.tag_name == "v1.0.0") | .prerelease')" = false

printf 'corrupt-upload %s.sig\n' "$B" >"$work/gh/faults"
refuse "an upload GitHub changed" 'GitHub holds other bytes' publish v0.3.0 "$ISO"
printf 'rename-upload %s\n' "$B" >"$work/gh/faults"
refuse "an upload GitHub renamed" 'GitHub holds other bytes, or another name' publish v0.4.0 "$ISO"
refuse "no token" 'GH_TOKEN is not set' env -u GH_TOKEN bash "$REL" publish simurlabs/os v0.5.0 "$ISO"

echo "release-iso: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
