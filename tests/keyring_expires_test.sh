#!/usr/bin/env bash
# The keyring package records when its key expires for `simurvan doctor`
# (crates/simurvan-doctor/src/repo_key.rs): seconds since 1970, or `never`
# for a key without an expiry date, and never an empty file (what a cut-off
# write leaves; audit RC-8). Runs packaging/simurvan-keyring/PKGBUILD's
# package() against throwaway keys. Needs gpg only.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

# One package() run for a key made with `expire` (gpg's word: `never`, or a
# date): prints what simurvan.expires holds.
build() {
    local expire=$1 gh fpr tree
    gh=$work/gnupg-$expire
    install -d -m 700 "$gh"
    GNUPGHOME=$gh gpg --batch --quiet --passphrase '' \
        --quick-generate-key "Keyring test <test@example.invalid>" ed25519 sign "$expire" 2>/dev/null
    fpr=$(GNUPGHOME=$gh gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    tree=$work/tree-$expire
    install -d "$tree/simurvan-keyring" "$tree/pkg"
    GNUPGHOME=$gh gpg --batch --armor --export "$fpr" >"$tree/simurvan-keyring/simurvan.asc"
    printf 'REPO_TRUSTED_FPRS="%s"\nREPO_REVOKED_FPRS=""\n' "$fpr" >"$tree/repo.conf"
    (
        # shellcheck source=../packaging/simurvan-keyring/PKGBUILD
        source "$ROOT/packaging/simurvan-keyring/PKGBUILD"
        startdir=$tree/simurvan-keyring pkgdir=$tree/pkg package
    ) >/dev/null
    cat "$tree/pkg/usr/share/pacman/keyrings/simurvan.expires"
}

check() {
    local what=$1 got=$2 want=$3
    if [[ $got =~ $want ]]; then
        echo "ok: $what"
    else
        echo "FAIL $what: simurvan.expires holds '$got', wanted /$want/"
        fails=$((fails + 1))
    fi
}

check "a key without an expiry date is written as never" "$(build never)" '^never$'
check "a key that expires is written as seconds since 1970" "$(build 2099-01-01)" '^[0-9]+$'

((fails == 0)) || exit 1
