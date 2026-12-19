#!/usr/bin/env bash
# The stable channel's lock file (ADR 0013): which exact package files
# stable serves, and from when.
#
#   channel-lock.sh cut DIR SOAK_DAYS NOW        write a lock for the packages in DIR
#   channel-lock.sh verify LOCK DIR [BASE_LOCK]  files, checksums, signatures, versions
#   channel-lock.sh due LOCK NOW                 exit 0 once soak_until has passed
#   channel-lock.sh files LOCK                   the locked file names
#   channel-lock.sh same LOCK DB                 exit 0 if the database serves exactly the lock
#   channel-lock.sh contents PACKAGE             what it installs, without build time and packager
#
# NOW is seconds since 1970 (date +%s). The lock is plain text:
#
#   cut=2026-11-29T07:00:00Z
#   soak_until=2026-12-06T07:00:00Z
#   <sha256>  <package file>          (one per package; sha256sum -c format)
#
# and optionally `rollback=yes`, which lets versions go back (a revert).
# verify needs the signing key in gpg's keyring and pacman's vercmp; each
# signature is held to packaging/signature.sh's rule (one good signature,
# not by an expired or revoked key) and must be by a key of
# REPO_TRUSTED_FPRS (SIG_TRUSTED_FPRS in tests).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"

die() { printf 'channel-lock: %s\n' "$*" >&2; exit 1; }
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
key() { # key LOCK NAME: the value of NAME=
    sed -nE "s/^$2=(.*)$/\\1/p" "$1" | tail -n1
}
entries() { # entries LOCK: "sha256 file" lines; fails on any other line
    local bad
    bad=$(grep -vE '^([0-9a-f]{64}  [^ /]+\.pkg\.tar\.[a-z0-9]+|#.*|(cut|soak_until|rollback)=.*|)$' "$1" || true)
    [[ -z $bad ]] || { printf 'bad line: %s\n' "$bad" >&2; return 1; }
    grep -E '^[0-9a-f]{64}  ' "$1" || true
}
pkginfo() { # pkginfo FILE FIELD
    bsdtar -xOf "$1" .PKGINFO | sed -nE "s/^$2 = (.*)$/\\1/p" | head -n1
}
epoch() { date -u -d "$1" +%s 2>/dev/null || die "not a time: $1"; }

cmd=${1:-}
shift || true
case $cmd in
cut)
    dir=${1:?DIR} days=${2:?SOAK_DAYS} now=${3:?NOW}
    [[ $days =~ ^[0-9]+$ && $now =~ ^[0-9]+$ ]] || die "SOAK_DAYS and NOW are whole numbers"
    mapfile -t pkgs < <(cd "$dir" && compgen -G '*.pkg.tar.*' | grep -v '\.sig$' | sort)
    ((${#pkgs[@]})) || die "no packages in $dir"
    printf '# simurvan stable channel (ADR 0013). Written by the Promote workflow:\n'
    printf '# review it in its pull request; stable serves exactly these files.\n'
    printf 'cut=%s\n' "$(iso "$now")"
    printf 'soak_until=%s\n' "$(iso $((now + days * 86400)))"
    (cd "$dir" && sha256sum -- "${pkgs[@]}")
    ;;
verify)
    lock=${1:?LOCK} dir=${2:?DIR} base=${3:-}
    lines=$(entries "$lock") || die "$lock has lines that are not entries"
    [[ -n $lines ]] || die "$lock names no packages"
    [[ $(key "$lock" soak_until) ]] || die "$lock has no soak_until"
    epoch "$(key "$lock" soak_until)" >/dev/null
    (cd "$dir" && sha256sum --quiet -c) <<<"$lines" || die "a locked file is missing or changed"
    declare -A ver=()
    while read -r _ f; do
        sigerr=$(sig_verify "$dir/$f.sig" "$dir/$f") || die "$f: no valid signature: $sigerr"
        n=$(pkginfo "$dir/$f" pkgname) v=$(pkginfo "$dir/$f" pkgver)
        [[ -n $n && -n $v ]] || die "$f: no package name or version"
        [[ -z ${ver[$n]:-} ]] || die "$n is locked twice"
        ver[$n]=$v
    done <<<"$lines"
    if [[ -n $base && -f $base ]]; then
        rollback=$(key "$lock" rollback)
        while read -r _ f; do
            # The base lock's versions come from its file names: name-ver-rel-arch.
            for n in "${!ver[@]}"; do
                [[ $f =~ ^$n-([^-]+-[^-]+)-[^-]+\.pkg\.tar\. ]] || continue
                old=${BASH_REMATCH[1]}
                # A vercmp that cannot run must stop the check, not read as
                # "not older" and let a step back through.
                c=$(vercmp "${ver[$n]}" "$old") && [[ $c =~ ^-?[0-9]+$ ]] ||
                    die "cannot compare $n ${ver[$n]} with $old (vercmp, from pacman, is needed)"
                if ((c < 0)) && [[ $rollback != yes ]]; then
                    die "$n would go back from $old to ${ver[$n]} (rollback=yes allows a revert)"
                fi
                continue 2
            done
            die "$f is in stable but has no package in the new lock"
        done < <(entries "$base")
    fi
    printf 'ok: %s\n' "$(for n in "${!ver[@]}"; do printf '%s %s, ' "$n" "${ver[$n]}"; done | sed 's/, $//')"
    ;;
due)
    lock=${1:?LOCK} now=${2:?NOW}
    s=$(key "$lock" soak_until)
    [[ -n $s ]] || die "$lock has no soak_until"
    ((now >= $(epoch "$s")))
    ;;
files)
    entries "${1:?LOCK}" | awk '{ print $2 }'
    ;;
same)
    lock=${1:?LOCK} db=${2:?DB}
    want=$(entries "$lock" | sort)
    have=$(tar -xzOf "$db" --wildcards '*/desc' | awk '
        /^%FILENAME%$/ { getline; f = $0 }
        /^%SHA256SUM%$/ { getline; s = $0 }
        /^$/ && f != "" && s != "" { print s "  " f; f = s = "" }
        END { if (f != "" && s != "") print s "  " f }' | sort)
    [[ $want == "$have" ]]
    ;;
contents)
    # Two builds of one version differ in bytes (build time); what they
    # install must not. Compared before a published version is kept.
    pkg=${1:?PACKAGE}
    d=$(mktemp -d)
    bsdtar -xf "$pkg" -C "$d"
    (
        cd "$d"
        grep -vE '^(builddate|packager) = ' .PKGINFO
        find . -mindepth 1 ! -name .PKGINFO ! -name .BUILDINFO ! -name .MTREE -printf '%P %y %m %l\n' | sort
        find . -type f ! -name .PKGINFO ! -name .BUILDINFO ! -name .MTREE -print0 | sort -z | xargs -0r sha256sum
    )
    rm -rf -- "$d"
    ;;
*) die "usage: channel-lock.sh cut|verify|due|files|same|contents ..." ;;
esac
