#!/usr/bin/env bash
# The aarch64 base for one snapshot date (ADR 0016): the packages an
# installed system needs, resolved by pacman against Arch Linux Ports
# (drzee.net), each one checked against upstream's database and key, and
# signed again with ours into two repositories, simurvan-core and
# simurvan-extra.
#
# The copy is packaging/aarch64.lock (ADR 0017): written from upstream by
# `lock` in a pull request, and read by everything else, which never
# resolves upstream again.
#
#   packaging/aarch64-snapshot.sh lock WORK      resolve upstream, gate, verify,
#                                                write packaging/aarch64.lock
#   KEY_FPR=... packaging/aarch64-snapshot.sh all WORK
#                                                the lock's files (from our
#                                                release when published, else
#                                                upstream), checked against the
#                                                lock, gated, signed into
#                                                WORK/repo/<repo>, closure checked
#   packaging/aarch64-snapshot.sh roots          the package names resolve starts from
#   packaging/aarch64-snapshot.sh tag REPO       the release tag of REPO for the date
#
# Steps on their own: resolve (upstream into WORK/list.tsv: repo, name,
# version, file), fetch (WORK/pool, verified), repos, gate, closure.
#
# Settings: packaging/aarch64.conf, the date: packaging/snapshot.conf.
# For tests: AARCH64_CONF (another settings file), AARCH64_LOCK (another
# lock), AARCH64_ROOTS (names to resolve instead of roots), X86_DB_URL (the
# x86_64 databases' base, normally the archive's day) and
# AARCH64_PINNED_URL (where our releases are, normally REPO_URL). resolve,
# lock and all need pacman (Arch Linux) and root (pacman -Sy, into WORK
# only: the machine's own pacman database and configuration are not
# touched).

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/.." && pwd)
# shellcheck source=aarch64.conf
source "${AARCH64_CONF:-$HERE/aarch64.conf}"
# shellcheck source=snapshot.conf
source "$HERE/snapshot.conf"
# shellcheck source=repo.conf
source "$HERE/repo.conf"
LOCK=${AARCH64_LOCK:-$HERE/aarch64.lock}
PINNED_URL=${AARCH64_PINNED_URL:-$REPO_URL}
die() { printf 'aarch64-snapshot: %s\n' "$*" >&2; exit 1; }
say() { printf '==> %s\n' "$*"; }

# Download URL/destination pairs (two lines each, from stdin). GitHub's
# release storage sometimes answers 500 for a minute or more (2026-12-02:
# the same few files, three CI runs in a row), longer than curl's own
# retries wait, so the files still missing get more passes, one at a time
# after a pause. A file is written to .part and moved into place only when
# complete, so a broken transfer never counts as a download. A file:// URL
# (a local mirror, the tests' stand-ins) is there or it is not: it gets no
# retries and no pauses, which only the network needs.
download() {
    local all left pass passes=${DOWNLOAD_PASSES:-4} n
    all=$(mktemp) left=$(mktemp)
    cat >"$all"
    for ((pass = 1; pass <= passes; pass++)); do
        missing "$all" >"$left"
        [[ -s $left ]] || break
        if ((pass > 1)); then
            sed -n 'p;n' "$left" | grep -v '^file:' >/dev/null || break
            say "$(($(wc -l <"$left") / 2)) file(s) still missing; pass $pass of $passes after ${DOWNLOAD_PAUSE:-30}s"
            sleep "${DOWNLOAD_PAUSE:-30}"
        fi
        # sh expands $1 and $2, and splits $r on purpose.
        # shellcheck disable=SC2016
        xargs -r -d '\n' -n2 -P"$((pass == 1 ? 8 : 1))" \
            sh -c 'r="--retry 5 --retry-all-errors"; case $1 in file:*) r= ;; esac
                curl -fsSL $r -o "$2.part" "$1" && mv -f -- "$2.part" "$2"' _ <"$left" || :
    done
    missing "$all" >"$left"
    n=$(($(wc -l <"$left") / 2))
    if ((n > 0)); then
        sed -n 'p;n' "$left" | sed 's/^/  missing: /' >&2
        rm -f -- "$all" "$left"
        return 1
    fi
    rm -f -- "$all" "$left"
}
# The pairs of FILE whose destination does not exist yet.
missing() { while IFS= read -r u && IFS= read -r d; do [[ -s $d ]] || printf '%s\n%s\n' "$u" "$d"; done <"$1"; }

# desc_field DESC FIELD: the first value of %FIELD% in a pacman desc file.
desc_field() { awk -v f="%$2%" '$0 == f { getline; print; exit }' "$1"; }

# Read a PKGBUILD's variables, as makepkg would for aarch64 (in a
# subshell: it sets globals). A PKGBUILD is not written for set -eu.
pkgbuild_vars() {
    set +eu
    # shellcheck disable=SC2034  # read by the PKGBUILD
    CARCH=aarch64
    arch=() depends=() depends_aarch64=() makedepends=() makedepends_aarch64=()
    # shellcheck disable=SC1090
    source "$1" >/dev/null 2>&1 || die "cannot read $1"
    set -eu
}

# Is the PKGBUILD just read built for aarch64? A package Simurvan builds for
# x86_64 only (hyprland, ADR 0038) is Arch Linux ARM's on aarch64: copied,
# and its build dependencies are no roots.
for_aarch64() {
    # shellcheck disable=SC2154  # set by the PKGBUILD
    [[ " ${arch[*]} " == *" aarch64 "* || " ${arch[*]} " == *" any "* ]]
}

# Package names our own repository builds ([simurvan]) for aarch64; never
# copied.
own_names() {
    local b
    for b in "$HERE"/*/PKGBUILD; do
        (
            pkgbuild_vars "$b"
            for_aarch64 || exit 0
            # shellcheck disable=SC2154
            printf '%s\n' "${pkgname[@]}"
        )
    done | sort -u
}

# The packages to resolve: AARCH64_BASE, the installer's list, the extra
# list, AARCH64_BUILD and the dependencies and build dependencies of our
# own packages (not the packages, which [simurvan] serves), so [simurvan]
# builds on aarch64 against the same copy (ADR 0017). Version constraints
# are dropped: the version is the snapshot's, and the gate compares what
# matters.
roots() {
    local own b
    own=$(own_names)
    {
        # shellcheck disable=SC2086  # a word list
        printf '%s\n' $AARCH64_BASE ${AARCH64_BUILD:-}
        sed -e 's/#.*//' "$ROOT"/installer/packages/*.txt "$HERE/aarch64-extra.txt"
        for b in "$HERE"/*/PKGBUILD; do
            (
                pkgbuild_vars "$b"
                for_aarch64 || exit 0
                # shellcheck disable=SC2154
                # shellcheck disable=SC2154
                printf '%s\n' "${depends[@]}" "${depends_aarch64[@]}" "${makedepends[@]}" "${makedepends_aarch64[@]}"
            )
        done
    } | sed -E 's/[<>=].*//; s/[[:space:]]+//g' | grep -v '^$' | sort -u | grep -vxF -f <(printf '%s\n' "$own")
}

pacman_conf() { # pacman_conf WORK
    local r
    {
        printf '[options]\nArchitecture = aarch64\n'
        # Upstream databases are unsigned: each package is checked in
        # fetch, against the SHA-256 here and the upstream key.
        printf 'SigLevel = Never\n'
        for r in $AARCH64_REPOS; do
            # shellcheck disable=SC2016  # pacman's variable
            printf '[%s]\nServer = %s/$repo/os/$arch\n' "$r" "$AARCH64_UPSTREAM"
        done
    } >"$1/pacman.conf"
}

resolve() {
    local w=$1
    command -v pacman >/dev/null || die "resolve needs pacman"
    mkdir -p -- "$w/db" "$w/cache"
    pacman_conf "$w"
    local p=(pacman --config "$w/pacman.conf" --dbpath "$w/db" --cachedir "$w/cache" --noconfirm --disable-sandbox)
    "${p[@]}" -Syy >/dev/null || die "cannot read the upstream databases"
    if [[ -n ${AARCH64_ROOTS:-} ]]; then
        read -ra want <<<"$AARCH64_ROOTS"
    else
        mapfile -t want < <(roots)
    fi
    ((${#want[@]})) || die "nothing to resolve"
    # pacman's own resolver, from an empty system: every package the
    # targets pull in, with the provider pacman would pick on install.
    "${p[@]}" -Sp --print-format '%r	%n	%v	%l' "${want[@]}" >"$w/resolved" ||
        die "pacman cannot resolve the set (a package is missing upstream?)"
    awk -F'\t' 'BEGIN { OFS = "\t" } { n = split($4, u, "/"); print $1, $2, $3, u[n] }' "$w/resolved" |
        sort -t$'\t' -k1,1 -k2,2 >"$w/list.tsv"
    local r
    while read -r r; do
        [[ " $AARCH64_REPOS " == *" $r "* ]] || die "resolved into an unknown repository: $r"
    done < <(cut -f1 "$w/list.tsv" | sort -u)
    say "resolved $(wc -l <"$w/list.tsv") packages ($(cut -f1 "$w/list.tsv" | sort | uniq -c | awk '{ printf "%s %s ", $2, $1 }'))"
}

# The desc file of a package in a synced upstream database.
desc_of() { # desc_of WORK REPO NAME VERSION
    local d=$1/descs/$2
    if [[ ! -d $d ]]; then
        mkdir -p -- "$d"
        tar -xf "$1/db/sync/$2.db" -C "$d" || die "cannot read the $2 database"
    fi
    printf '%s/%s-%s/desc' "$d" "$3" "$4"
}

fetch_live() {
    local w=$1 repo name ver file desc sum gh
    [[ -s $w/list.tsv ]] || die "run resolve first"
    mkdir -p -- "$w/pool"
    gh=$(mktemp -d)
    trap 'rm -rf -- "$gh"' RETURN
    GNUPGHOME=$gh gpg --batch --quiet --import "$AARCH64_UPSTREAM_KEYFILE" 2>/dev/null || die "cannot import the upstream key"
    # Downloads in parallel; verification below, one by one.
    awk -F'\t' -v u="$AARCH64_UPSTREAM" -v p="$w/pool" '{
            print u "/" $1 "/os/aarch64/" $4; print p "/" $4
            print u "/" $1 "/os/aarch64/" $4 ".sig"; print p "/" $4 ".sig" }' "$w/list.tsv" |
        download || die "a download failed"
    while IFS=$'\t' read -r repo name ver file; do
        desc=$(desc_of "$w" "$repo" "$name" "$ver")
        [[ -f $desc ]] || die "$name $ver is not in the $repo database"
        [[ $(desc_field "$desc" FILENAME) == "$file" ]] || die "$file: not the file the database names"
        sum=$(desc_field "$desc" SHA256SUM)
        [[ $sum =~ ^[0-9a-f]{64}$ ]] || die "$file: no SHA-256 in the database"
        [[ $(sha256sum <"$w/pool/$file" | cut -d' ' -f1) == "$sum" ]] || die "$file: SHA-256 does not match the database"
        # The signature must be good and made by the pinned key (a subkey
        # of it counts; VALIDSIG's last field is the primary fingerprint).
        GNUPGHOME=$gh gpg --batch --status-fd 1 --verify "$w/pool/$file.sig" "$w/pool/$file" 2>/dev/null |
            awk -v k="$AARCH64_UPSTREAM_KEY" '$2 == "VALIDSIG" && $NF == k { ok = 1 } END { exit !ok }' ||
            die "$file: no valid signature by $AARCH64_UPSTREAM_KEY"
    done <"$w/list.tsv"
    say "verified $(wc -l <"$w/list.tsv") packages: SHA-256 and upstream signature"
}

# The release tag of a repository for the date: aarch64-core-2026.11.28.
tag() { printf 'aarch64-%s-%s\n' "$1" "${SNAPSHOT//\//.}"; }

# Write the lock (ADR 0017) from a resolved, fetched and verified WORK.
write_lock() {
    local w=$1 repo name ver file
    {
        printf '# The aarch64 copy (ADR 0017). Written by packaging/aarch64-snapshot.sh lock;\n'
        printf '# never edit by hand. repo, name, version, file, SHA-256 (tab-separated).\n'
        printf 'date=%s\n' "$SNAPSHOT"
        while IFS=$'\t' read -r repo name ver file; do
            printf '%s\t%s\t%s\t%s\t%s\n' "$repo" "$name" "$ver" "$file" "$(sha256sum <"$w/pool/$file" | cut -d' ' -f1)"
        done <"$w/list.tsv"
    } >"$LOCK.new"
    mv -- "$LOCK.new" "$LOCK"
    say "wrote $LOCK: $(wc -l <"$w/list.tsv") packages for $SNAPSHOT"
}

# Read and check the lock: WORK/list.tsv and WORK/lock.sums from it, and
# WORK/locked, which makes fetch and gate use it instead of upstream.
read_lock() {
    local w=$1 d
    [[ -f $LOCK ]] || die "no lock ($LOCK): write it with \`$0 lock WORK\` in a pull request"
    awk -F'\t' -v repos=" $AARCH64_REPOS " '
        /^#/ || /^$/ { next }
        /^date=/ { dates++; next }
        NF != 5 || index(repos, " " $1 " ") == 0 || $2 !~ /^[a-z0-9@._+-]+$/ || $3 == "" ||
        $4 !~ /^[^\/[:space:]]+\.pkg\.tar\.[a-z0-9]+$/ || $5 !~ /^[0-9a-f]{64}$/ {
            printf "bad lock line %d: %s\n", NR, $0 > "/dev/stderr"; bad = 1; next }
        seen_name[$2]++ || seen_file[$4]++ { printf "duplicate in lock: %s\n", $0 > "/dev/stderr"; bad = 1 }
        { n++ }
        END { if (dates != 1) { print "the lock needs exactly one date= line" > "/dev/stderr"; bad = 1 }
              if (n == 0) { print "the lock names no packages" > "/dev/stderr"; bad = 1 }
              exit bad }' "$LOCK" || die "the lock is malformed"
    d=$(sed -n 's/^date=//p' "$LOCK")
    [[ $d == "$SNAPSHOT" ]] || die "the lock is for $d, the snapshot is $SNAPSHOT: write a new lock"
    grep -vE '^(#|date=|$)' "$LOCK" | cut -f1-4 | sort -t$'\t' -k1,1 -k2,2 >"$w/list.tsv"
    grep -vE '^(#|date=|$)' "$LOCK" | awk -F'\t' '{ print $5 "  " $4 }' >"$w/lock.sums"
    : >"$w/locked"
    say "lock: $(wc -l <"$w/list.tsv") packages for $SNAPSHOT"
}

# The lock's files: from our release for the date when it is published,
# else from upstream (with upstream's signature). Either way every file
# must have the lock's SHA-256.
fetch_locked() {
    local w=$1 r base gh=''
    mkdir -p -- "$w/pool"
    for r in $AARCH64_REPOS; do
        grep -q "^$r	" "$w/list.tsv" || continue
        base=$PINNED_URL/$(tag "$r")
        if curl -fsSL --retry 3 -o /dev/null "$base/simurvan-$r.db" 2>/dev/null; then
            say "simurvan-$r: from our release $(tag "$r")"
            # URL and destination, two lines per file; sh expands $1 and $2.
            # shellcheck disable=SC2016
            awk -F'\t' -v r="$r" '$1 == r { print $4 }' "$w/list.tsv" | while read -r f; do
                printf '%s/%s\n%s\n' "$base" "$(safe_name "$f")" "$w/pool/$f"
            done | download || die "a download from $(tag "$r") failed"
        else
            say "simurvan-$r: from upstream (not published yet)"
            if [[ -z $gh ]]; then
                gh=$(mktemp -d)
                GNUPGHOME=$gh gpg --batch --quiet --import "$AARCH64_UPSTREAM_KEYFILE" 2>/dev/null || die "cannot import the upstream key"
            fi
            awk -F'\t' -v r="$r" -v u="$AARCH64_UPSTREAM" -v p="$w/pool" '$1 == r {
                    print u "/" $1 "/os/aarch64/" $4; print p "/" $4
                    print u "/" $1 "/os/aarch64/" $4 ".sig"; print p "/" $4 ".sig" }' "$w/list.tsv" |
                download || die "a download failed (upstream no longer has a locked file? then a new lock and date)"
            while read -r f; do
                GNUPGHOME=$gh gpg --batch --status-fd 1 --verify "$w/pool/$f.sig" "$w/pool/$f" 2>/dev/null |
                    awk -v k="$AARCH64_UPSTREAM_KEY" '$2 == "VALIDSIG" && $NF == k { ok = 1 } END { exit !ok }' ||
                    die "$f: no valid signature by $AARCH64_UPSTREAM_KEY"
            done < <(awk -F'\t' -v r="$r" '$1 == r { print $4 }' "$w/list.tsv")
        fi
    done
    [[ -z $gh ]] || rm -rf -- "$gh"
    (cd "$w/pool" && sha256sum --quiet --strict -c "$w/lock.sums") >&2 || die "a file does not match the lock's SHA-256"
    say "verified $(wc -l <"$w/list.tsv") packages against the lock"
}

fetch() { if [[ -f $1/locked ]]; then fetch_locked "$1"; else fetch_live "$1"; fi; }

# pacman, against the built repositories alone, must pick exactly the
# lock's packages for the roots (ADR 0017): nothing missing, nothing extra.
closure() {
    local w=$1 c=$1/closure r want
    command -v pacman >/dev/null || die "closure needs pacman"
    rm -rf -- "$c"
    mkdir -p -- "$c/db" "$c/cache"
    {
        printf '[options]\nArchitecture = aarch64\nSigLevel = Never\n'
        for r in $AARCH64_REPOS; do
            if [[ -d $w/repo/$r ]]; then
                printf '[simurvan-%s]\nServer = file://%s/repo/%s\n' "$r" "$w" "$r"
            fi
        done
    } >"$c/pacman.conf"
    local p=(pacman --config "$c/pacman.conf" --dbpath "$c/db" --cachedir "$c/cache" --noconfirm --disable-sandbox)
    "${p[@]}" -Sy >/dev/null || die "cannot read the built repositories"
    if [[ -n ${AARCH64_ROOTS:-} ]]; then
        read -ra want <<<"$AARCH64_ROOTS"
    else
        mapfile -t want < <(roots)
    fi
    "${p[@]}" -Sp --print-format '%r	%n	%v' "${want[@]}" | LC_ALL=C sort >"$c/got" ||
        die "the roots do not resolve against the copy (a root added without a new lock?)"
    awk -F'\t' 'BEGIN { OFS = "\t" } { print "simurvan-" $1, $2, $3 }' "$w/list.tsv" | LC_ALL=C sort >"$c/want"
    # comm, not diff or cmp: coreutils is in every image this runs in.
    local d
    d=$(LC_ALL=C comm -3 -- "$c/want" "$c/got")
    if [[ -n $d ]]; then
        sed 's/^\t/  resolved, not in the lock: /; t; s/^/  in the lock, not resolved: /' <<<"$d" >&2
        die "the copy is not exactly the roots' closure: write a new lock"
    fi
    say "closure: the roots resolve to exactly the lock's $(wc -l <"$c/want") packages"
}

# A file name in the set GitHub keeps as uploaded: [A-Za-z0-9._-].
safe_name() { LC_ALL=C tr -c 'A-Za-z0-9._-' '_' <<<"$1" | head -c "${#1}"; }

repos() {
    local w=$1 r files n
    [[ -n ${KEY_FPR:-} ]] || die "KEY_FPR is not set"
    [[ -s $w/list.tsv ]] || die "run resolve and fetch first"
    for r in $AARCH64_REPOS; do
        mapfile -t files < <(awk -F'\t' -v r="$r" '$1 == r { print $4 }' "$w/list.tsv")
        n=${#files[@]}
        ((n)) || continue
        ((2 * n + 4 <= AARCH64_ASSET_LIMIT)) ||
            die "simurvan-$r would have $((2 * n + 4)) assets, over $AARCH64_ASSET_LIMIT (ADR 0016: a new ADR, never fewer packages)"
        # GitHub renames release assets with characters outside
        # [A-Za-z0-9._-] (an epoch's ":", a "+"), and pacman asks for the
        # name the database gives. So the copy names each file in that set;
        # pacman reads the package's name and version from inside it.
        rm -rf -- "$w/repo/$r" "$w/stage/$r"
        mkdir -p -- "$w/stage/$r"
        local f safe staged=()
        for f in "${files[@]}"; do
            safe=$(safe_name "$f")
            [[ ! -e $w/stage/$r/$safe ]] || die "two files would both be named $safe"
            ln -- "$w/pool/$f" "$w/stage/$r/$safe" 2>/dev/null || cp -- "$w/pool/$f" "$w/stage/$r/$safe"
            staged+=("$safe")
        done
        (cd "$w/stage/$r" && DB_NAME=simurvan-$r bash "$HERE/make-repo.sh" "$w/repo/$r" "${staged[@]}") >/dev/null
        say "simurvan-$r: $n packages, $((2 * n + 4)) assets, signed by $KEY_FPR"
    done
}

gate() {
    local w=$1 r base n av xv bad=0
    local x=$w/x86 locked=0
    [[ -f $w/locked ]] && locked=1
    ((locked)) || [[ -d $w/db/sync ]] || die "run resolve first"
    base=${X86_DB_URL:-$ARCHIVE_URL/$SNAPSHOT}
    mkdir -p -- "$x"
    for r in $AARCH64_REPOS; do
        curl -fsSL --retry 5 -o "$x/$r.db" "$base/$r/os/x86_64/$r.db" || die "cannot download the x86_64 $r database"
    done
    # name<TAB>version for both architectures, first repository wins.
    vers() { # vers DIR
        for r in $AARCH64_REPOS; do
            tar -xOf "$1/$r.db" --wildcards '*/desc' | awk '
                /^%NAME%$/ { getline; n = $0 } /^%VERSION%$/ { getline; print n "\t" $0 }'
        done | awk -F'\t' '!seen[$1]++' | sort
    }
    # From the lock, only what the copy holds is gated; from upstream (when
    # the lock is written), its whole database.
    if ((locked)); then
        cut -f2,3 "$w/list.tsv" | sort >"$w/aarch64.versions"
    else
        vers "$w/db/sync" >"$w/aarch64.versions"
    fi
    vers "$x" >"$x/versions"
    for n in $AARCH64_GATE; do
        av=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$w/aarch64.versions")
        xv=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$x/versions")
        if [[ -n $av && $av == "$xv" ]]; then
            say "gate $n $av"
        elif ((locked)) && [[ -z $av ]]; then
            say "gate $n: not in the copy"
        else
            printf 'GATE %s: aarch64 %s, x86_64 %s\n' "$n" "${av:-missing}" "${xv:-missing}" >&2
            bad=1
        fi
    done
    # Every other difference in the copied set, listed for the pull request.
    while IFS=$'\t' read -r _ n av _; do
        xv=$(awk -F'\t' -v n="$n" '$1 == n { print $2 }' "$x/versions")
        [[ $av == "$xv" ]] && continue
        printf 'differs %s: aarch64 %s, x86_64 %s\n' "$n" "$av" "${xv:-none}"
    done <"$w/list.tsv" | tee "$w/differences"
    say "$(wc -l <"$w/differences") copied packages differ from x86_64 $SNAPSHOT"
    ((bad == 0)) || die "version gate failed"
}

cmd=${1:-}
case $cmd in
roots) roots; exit ;;
tag) tag "${2:?REPO}"; exit ;;
esac
w=${2:-}
[[ -n $w ]] || die "usage: $0 lock|all|resolve|fetch|repos|gate|closure WORK"
mkdir -p -- "$w"
w=$(cd -- "$w" && pwd)
case $cmd in
resolve | fetch | repos | gate | closure) "$cmd" "$w" ;;
# One step per statement: errexit does not reach into a function that is
# part of an && list.
lock)
    rm -f -- "$w/locked"
    resolve "$w"
    gate "$w"
    fetch_live "$w"
    write_lock "$w"
    ;;
all)
    read_lock "$w"
    gate "$w"
    fetch_locked "$w"
    repos "$w"
    closure "$w"
    ;;
*) die "unknown command: $cmd" ;;
esac
