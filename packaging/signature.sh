# shellcheck shell=bash
# The one rule for a detached signature checked by gpg or gpgv, sourced by
# packaging/release-iso.sh, packaging/repo-audit.sh and
# packaging/key-transition.sh (audit RV-CI-6). It is the rule the installer
# holds a medium to (medium.rs, ADR 0146) and pacman holds a package to:
# gpg and gpgv exit 0 and print VALIDSIG for a signature by an expired or
# revoked key (EXPKEYSIG, REVKEYSIG) and for an expired signature (EXPSIG),
# and take a file with several signatures when one of them is good, so
# neither the exit code nor the first VALIDSIG says enough.
#
#   sig_signer STATUS
#
# STATUS is gpg's or gpgv's --status-fd output of a run that exited 0.
# Prints the primary key fingerprint of its one good signature; refuses
# (prints why, returns 1) any BADSIG, ERRSIG, NO_PUBKEY, EXPKEYSIG,
# REVKEYSIG or EXPSIG, more than one signature (NEWSIG, GOODSIG or
# VALIDSIG), no GOODSIG or VALIDSIG, and a VALIDSIG that does not name its
# keys by whole fingerprints. The caller holds the fingerprint to the key
# it trusts.
sig_signer() {
    local status=$1 w n f primary
    local -A why=([BADSIG]="a bad signature" [ERRSIG]="a signature that cannot be checked"
        [NO_PUBKEY]="a signature by a key it does not hold" [EXPKEYSIG]="a signature by a key that has expired"
        [REVKEYSIG]="a signature by a key that is revoked" [EXPSIG]="a signature that has expired")
    for w in BADSIG ERRSIG NO_PUBKEY EXPKEYSIG REVKEYSIG EXPSIG; do
        if grep -Eq "^\[GNUPG:\] $w( |$)" <<<"$status"; then
            printf '%s' "${why[$w]} ($w)"
            return 1
        fi
    done
    for w in NEWSIG GOODSIG VALIDSIG; do
        n=$(grep -Ec "^\[GNUPG:\] $w( |$)" <<<"$status" || true)
        if ((n > 1)); then
            printf 'more than one signature (%d %s)' "$n" "$w"
            return 1
        fi
        if ((n == 0)) && [[ $w != NEWSIG ]]; then
            printf 'no good signature (no %s)' "$w"
            return 1
        fi
    done
    # VALIDSIG <signing key> <date> <ts> <expire> <ver> <res> <pk algo>
    # <hash algo> <class> <primary key>; an older gpg leaves the primary
    # out, and the signing key is then the key.
    f=$(awk '$1 == "[GNUPG:]" && $2 == "VALIDSIG" { print $3, $12 }' <<<"$status")
    read -r w primary <<<"$f"
    primary=${primary:-$w}
    for f in "$w" "$primary"; do
        [[ $f =~ ^([0-9A-Fa-f]{40}|[0-9A-Fa-f]{64})$ ]] || {
            printf 'a signature whose key is not named by its fingerprint (%s)' "${f:-none}"
            return 1
        }
    done
    printf '%s' "${primary^^}"
}
