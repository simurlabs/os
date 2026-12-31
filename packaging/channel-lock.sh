#!/usr/bin/env bash
# The channels and the stable lock (ADR 0013, 0374, 0383). Edge (testing)
# is every green push to main; Release candidate (rc) every green push to
# the newest release/X.Y branch; Stable exactly the files stable.lock names,
# cut from what rc serves when Saman releases, the same bytes.
#
#   channel-lock.sh feed BRANCH VERSION            the channel a green push of BRANCH
#                                                  feeds (testing or rc), VERSION
#                                                  being its Cargo.toml version
#   channel-lock.sh behind DB VERSION              exit 0 when the channel DB already
#                                                  serves a newer simurvan line
#   channel-lock.sh superseded DB COUNT           exit 0 when DB serves a simurvan built
#                                                  from more commits than COUNT (a later
#                                                  commit of the same line was published)
#   channel-lock.sh reuse DB [RECIPES]             the files of DB (a channel's database)
#                                                  whose version is the one this
#                                                  checkout's recipe builds: rc takes
#                                                  those bytes, never a rebuild
#   channel-lock.sh lacks DB RECIPES [OWN]         the recipe folders of RECIPES (the pinned
#                                                  recipes repository's pkgbuilds/, ADR 0388)
#                                                  with a package DB does not serve, or serves
#                                                  older than the recipe's version; a recipe
#                                                  naming a package OWN's recipes build is
#                                                  left out
#   channel-lock.sh keep OUT RECIPES < FOLDERS     remove from OUT every package no recipe
#                                                  folder of RECIPES named on stdin builds
#                                                  (what the channel no longer lacks when
#                                                  the publish holds its lock, ADR 0388)
#   channel-lock.sh take CHANNEL DIR OUT LIST      download into DIR the files LIST names
#                                                  (what `reuse` chose when the build ran),
#                                                  from CHANNEL with their signatures, each
#                                                  checked, and remove from OUT the builds of
#                                                  the same packages; a file CHANNEL no longer
#                                                  has stops it
#   channel-lock.sh start LINE                     set Cargo.toml and Cargo.lock (in
#                                                  the current directory) to LINE.0-rc.1,
#                                                  a new release branch's first version
#   channel-lock.sh cut DIR NOW CHANNEL VERSION   the stable lock of the packages in DIR
#   channel-lock.sh verify LOCK DIR [BASE_LOCK]    files, checksums, signatures, versions
#   channel-lock.sh due LOCK NOW                   exit 0 once soak_until has passed
#   channel-lock.sh files LOCK                     the locked file names
#   channel-lock.sh version LOCK                   the version it names
#   channel-lock.sh same LOCK DB                   exit 0 if the database serves exactly the lock
#   channel-lock.sh contents PACKAGE               what it installs, without build time and packager
#
# NOW is seconds since 1970 (date +%s). The lock is plain text:
#
#   cut=<when the candidate was cut, UTC>
#   soak_until=<from when it may be served: the cut, or the release>
#   channel=rc|stable
#   version=0.2.0-rc.1
#   <sha256>  <package file>          (one per package; sha256sum -c format)
#
# and optionally `rollback=yes`, which lets versions go back (a revert).
# A lock naming a version holds the simurvan package to it (0.2.0-rc.1 is
# pkgver 0.2.0rc1.rN.gHASH, packaging/simurvan/PKGBUILD). verify needs the
# signing key in gpg's keyring and pacman's vercmp; each signature is held
# to packaging/signature.sh's rule (one good signature, not by an expired
# or revoked key) and must be by a key of REPO_TRUSTED_FPRS
# (SIG_TRUSTED_FPRS in tests).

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
    bad=$(grep -vE '^([0-9a-f]{64}  [^ /]+\.pkg\.tar\.[a-z0-9]+|#.*|(cut|soak_until|rollback|channel|version)=.*|)$' "$1" || true)
    [[ -z $bad ]] || { printf 'bad line: %s\n' "$bad" >&2; return 1; }
    grep -E '^[0-9a-f]{64}  ' "$1" || true
}
pkginfo() { # pkginfo FILE FIELD
    bsdtar -xOf "$1" .PKGINFO | sed -nE "s/^$2 = (.*)$/\\1/p" | head -n1
}
epoch() { date -u -d "$1" +%s 2>/dev/null || die "not a time: $1"; }
good_version() { [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$ ]]; }
pkgver_of() { # pkgver_of VERSION: 0.2.0-rc.1 -> 0.2.0rc1, as the PKGBUILD maps it
    local v=$1 pre
    [[ $v == *-* ]] || { printf '%s' "$v"; return; }
    pre=${v#*-}
    printf '%s%s' "${v%%-*}" "${pre//./}"
}

cmd=${1:-}
shift || true
case $cmd in
cut)
    dir=${1:?DIR} now=${2:?NOW} channel=${3:?CHANNEL} version=${4:?VERSION}
    [[ $now =~ ^[0-9]+$ ]] || die "NOW is a whole number"
    [[ $channel == stable ]] || die "only stable is locked; rc is every green push of its release branch (ADR 0383)"
    good_version "$version" || die "not a version: $version (0.2.0)"
    [[ $version != *-* ]] || die "a release is a final version (0.2.0), not $version: set it on the release branch and let rc serve it first"
    mapfile -t pkgs < <(cd "$dir" && compgen -G '*.pkg.tar.*' | grep -v '\.sig$' | sort)
    ((${#pkgs[@]})) || die "no packages in $dir"
    printf '# simurvan stable channel (ADR 0374, 0383): release %s, the files rc\n' "$version"
    printf '# served. Written by the Promote workflow; merging releases it.\n'
    printf 'cut=%s\n' "$(iso "$now")"
    printf 'soak_until=%s\n' "$(iso "$now")"
    printf 'channel=stable\nversion=%s\n' "$version"
    (cd "$dir" && sha256sum -- "${pkgs[@]}")
    ;;
superseded)
    db=${1:?DB} count=${2:?COUNT}
    [[ $count =~ ^[0-9]+$ ]] || die "COUNT is a whole number"
    [[ -s $db ]] || exit 1
    served=$(tar -xzOf "$db" --wildcards '*/desc' |
        awk '/^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; if (n == "simurvan") { print; exit } }')
    # pkgver ...r<commits>.g<hash>-<rel> (packaging/simurvan/PKGBUILD).
    [[ $served =~ \.r([0-9]+)\.g[0-9a-f]+-[0-9]+$ ]] || exit 1
    ((BASH_REMATCH[1] > count))
    ;;
reuse)
    db=${1:?DB} recipes=${2:-$HERE}
    # Each recipe is sourced from / (below): the folder must be absolute.
    recipes=$(cd -- "$recipes" && pwd) || die "no recipes folder ${2:-$HERE}"
    [[ -s $db ]] || exit 0
    # name<TAB>version for every package this checkout's recipes build,
    # epoch included as pacman writes it. A recipe whose pkgver is a
    # function's (simurvan: its commit) never matches a published one.
    declare -A want=()
    for r in "$recipes"/*/PKGBUILD; do
        [[ -f $r ]] || continue
        # shellcheck disable=SC2016
        while IFS=$'\t' read -r n v; do
            if [[ -n $n ]]; then want[$n]=$v; fi
        done < <(cd / && bash -c 'source "$1" >/dev/null 2>&1; v=$pkgver-$pkgrel; [[ -n ${epoch:-} ]] && v=$epoch:$v; for n in "${pkgname[@]}"; do printf "%s\t%s\n" "$n" "$v"; done' _ "$r")
    done
    while IFS=$'\t' read -r n v f; do
        if [[ -n ${want[$n]:-} && ${want[$n]} == "$v" ]]; then printf '%s\n' "$f"; fi
    done < <(tar -xzOf "$db" --wildcards '*/desc' |
        # A desc file names %FILENAME% and %NAME% before %VERSION%.
        awk '/^%FILENAME%$/ { getline; f = $0 } /^%NAME%$/ { getline; n = $0 }
             /^%VERSION%$/ { getline; print n "\t" $0 "\t" f }' | sort -u)
    ;;
lacks)
    db=${1:?DB} recipes=${2:?RECIPES} own=${3:-}
    # Each recipe is sourced from / (below): the folders must be absolute.
    recipes=$(cd -- "$recipes" 2>/dev/null && pwd) || die "no recipes folder $2"
    if [[ -n $own ]]; then own=$(cd -- "$own" 2>/dev/null && pwd) || die "no recipes folder $3"; fi
    # name<TAB>version of every package the channel serves (empty: none).
    declare -A served_now=() owned=()
    if [[ -s $db ]]; then
        while IFS=$'\t' read -r n v; do served_now[$n]=$v; done < <(tar -xzOf "$db" --wildcards '*/desc' |
            awk '/^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; print n "\t" $0 }')
    fi
    if [[ -n $own ]]; then
        for r in "$own"/*/PKGBUILD; do
            [[ -f $r ]] || continue
            # shellcheck disable=SC2016
            while IFS= read -r n; do if [[ -n $n ]]; then owned[$n]=1; fi; done < <(cd / && bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" "${pkgname[@]}"' _ "$r")
        done
    fi
    for r in "$recipes"/*/PKGBUILD; do
        [[ -f $r ]] || continue
        d=${r%/PKGBUILD} d=${d##*/} need=false skip=false
        # shellcheck disable=SC2016
        out=$(cd / && bash -c 'source "$1" >/dev/null 2>&1; v=$pkgver-$pkgrel; [[ -n ${epoch:-} ]] && v=$epoch:$v; for n in "${pkgname[@]}"; do printf "%s\t%s\n" "$n" "$v"; done' _ "$r") ||
            die "cannot read $r"
        [[ -n $out ]] || die "$r names no package"
        while IFS=$'\t' read -r n v; do
            [[ -n ${owned[$n]:-} ]] && skip=true
            # Not served, or served at another version that is not newer: a
            # channel a later pin already moved on is never stepped back.
            if [[ -z ${served_now[$n]:-} ]]; then
                need=true
            elif [[ ${served_now[$n]} != "$v" ]]; then
                c=$(vercmp "$v" "${served_now[$n]}") || die "cannot compare versions (vercmp)"
                [[ $c =~ ^-?[0-9]+$ ]] || die "vercmp said $c"
                ((c > 0)) && need=true
            fi
        done <<<"$out"
        if ! $skip && $need; then printf '%s\n' "$d"; fi
    done
    ;;
keep)
    out=${1:?OUT} recipes=${2:?RECIPES}
    recipes=$(cd -- "$recipes" 2>/dev/null && pwd) || die "no recipes folder $2"
    declare -A keep=()
    while IFS= read -r d; do
        [[ -n $d ]] || continue
        [[ $d =~ ^[A-Za-z0-9@._+-]+$ && -f $recipes/$d/PKGBUILD ]] || die "no recipe folder $d"
        # shellcheck disable=SC2016
        while IFS= read -r n; do if [[ -n $n ]]; then keep[$n]=1; fi; done < <(cd / && bash -c 'source "$1" >/dev/null 2>&1; printf "%s\n" "${pkgname[@]}"' _ "$recipes/$d/PKGBUILD")
    done
    for b in "$out"/*.pkg.tar.*; do
        [[ -f $b && $b != *.sig ]] || continue
        n=$(pkginfo "$b" pkgname)
        [[ -n $n ]] || die "${b##*/}: no package name"
        if [[ -z ${keep[$n]:-} ]]; then
            printf 'channel-lock: %s: the channel no longer lacks it; left out\n' "${b##*/}"
            rm -f -- "$b" "$b.sig"
        fi
    done
    ;;
take)
    from=${1:?CHANNEL} dir=${2:?DIR} out=${3:?OUT} list=${4:?LIST}
    mkdir -p -- "$dir"
    [[ -n ${SIG_TRUSTED_FPRS:-} ]] || gpg --batch --quiet --import "$HERE/simurvan-keyring/simurvan.asc" 2>/dev/null ||
        die "cannot import the repository key"
    # The exact files the build chose not to build: testing may have moved
    # on since, and a package the build skipped must never go missing.
    mapfile -t files < <(grep -v '^$' "$list" || true)
    for f in ${files[@]+"${files[@]}"}; do
        [[ $f =~ ^[A-Za-z0-9@._+-]+\.pkg\.tar\.[a-z0-9]+$ ]] || die "not a package file name: $f"
        for x in "" .sig; do
            curl -fsSL --retry 5 --retry-delay 2 -o "$dir/$f$x" "${TAKE_URL:-$REPO_URL}/$from/$f$x" ||
                die "cannot download $from/$f$x, which the build did not build because $from had it; nothing published"
        done
        sigerr=$(sig_verify "$dir/$f.sig" "$dir/$f") || die "$f: no valid signature: $sigerr"
        n=$(pkginfo "$dir/$f" pkgname)
        [[ -n $n ]] || die "$f: no package name"
        for b in "$out"/*.pkg.tar.*; do
            [[ -f $b && $b != *.sig ]] || continue
            if [[ $(pkginfo "$b" pkgname) == "$n" ]]; then
                rm -f -- "$b"
                echo "$n: $from's $f, not this run's build"
            fi
        done
        echo "taken: $f"
    done
    ;;
start)
    line=${1:?LINE}
    [[ $line =~ ^[0-9]+\.[0-9]+$ ]] || die "a release line is X.Y (1.2), not $line"
    [[ -f Cargo.toml && -f Cargo.lock ]] || die "no Cargo.toml and Cargo.lock here"
    old=$(sed -nE '/^\[workspace\.package\]/,/^\[/ s/^version = "([^"]+)"$/\1/p' Cargo.toml | head -n1)
    good_version "$old" || die "Cargo.toml's workspace version is not a version: '$old'"
    new=$line.0-rc.1
    c=$(vercmp "$(pkgver_of "$new")" "$(pkgver_of "$old")") && [[ $c =~ ^-?[0-9]+$ ]] || die "vercmp failed"
    ((c > 0)) || die "$new is not newer than main's $old"
    sed -i -E '/^\[workspace\.package\]/,/^\[/ s/^version = "[^"]+"$/version = "'"$new"'"/' Cargo.toml
    # The workspace's own crates in Cargo.lock: every simurvan* package at
    # the old version. A dependency from crates.io never has that version.
    awk -v old="$old" -v new="$new" '
        /^name = "simurvan/ { ours = 1 }
        /^name = / && !/^name = "simurvan/ { ours = 0 }
        ours && $0 == "version = \"" old "\"" { $0 = "version = \"" new "\""; ours = 0 }
        { print }' Cargo.lock >Cargo.lock.new && mv -f Cargo.lock.new Cargo.lock
    grep -q "^version = \"$new\"" Cargo.toml || die "Cargo.toml was not changed"
    ! grep -q "^version = \"$old\"" <(awk '/^name = "simurvan/ { getline; print }' Cargo.lock) ||
        die "Cargo.lock still names a simurvan crate at $old"
    echo "$new"
    ;;
feed)
    branch=${1:?BRANCH} version=${2:?VERSION}
    good_version "$version" || die "not a version: $version"
    case $branch in
    main) echo testing ;;
    release/*)
        line=${branch#release/}
        [[ $line =~ ^[0-9]+\.[0-9]+$ ]] || die "a release branch is release/X.Y (release/1.2), not $branch"
        [[ ${version%%-*} =~ ^${line//./\\.}\.[0-9]+$ ]] || die "$branch builds $line.Z, but Cargo.toml says $version"
        [[ $version != *-* || $version =~ -rc\.[0-9]+$ ]] || die "a release branch's version is X.Y.Z-rc.N or X.Y.Z, not $version"
        echo rc
        ;;
    *) die "$branch feeds no channel: only main (Edge) and release/X.Y (Release candidate) do" ;;
    esac
    ;;
behind)
    db=${1:?DB} version=${2:?VERSION}
    good_version "$version" || die "not a version: $version"
    [[ -s $db ]] || exit 1
    served=$(tar -xzOf "$db" --wildcards '*/desc' |
        awk '/^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; if (n == "simurvan") { print; exit } }')
    [[ -n $served ]] || exit 1
    # The line it serves against the line this push builds: 0.3.0rc1.r9.gX-1
    # against 0.2.1 is newer; the same line is never behind (rN decides).
    served_line=${served%%.r[0-9]*}
    served_line=${served_line%-*}
    ours=$(pkgver_of "$version")
    [[ $served_line != "$ours" ]] || exit 1
    c=$(vercmp "$served_line" "$ours") || die "vercmp failed"
    [[ $c =~ ^-?[0-9]+$ ]] || die "vercmp failed"
    ((c > 0))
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
    version=$(key "$lock" version)
    if [[ -n $version ]]; then
        good_version "$version" || die "$lock names no good version: $version"
        want=$(pkgver_of "$version")
        [[ -n ${ver[simurvan]:-} ]] || die "$lock names version $version but no simurvan package"
        # pkgver alone (pkgver-pkgrel in .PKGINFO): 0.2.0rc1.r12.gabc-1.
        [[ ${ver[simurvan]%-*} == "$want" || ${ver[simurvan]%-*} == "$want".r* ]] ||
            die "simurvan ${ver[simurvan]} is not version $version (its Cargo.toml version must be $version first)"
    fi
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
version)
    key "${1:?LOCK}" version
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
*) die "usage: channel-lock.sh cut|release|verify|due|files|version|same|contents ..." ;;
esac
