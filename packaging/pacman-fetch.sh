#!/usr/bin/env bash
# Download a pacman transaction's packages before running it (ADR 0019).
#
#   pacman-fetch [--config PACMAN_CONF] [--root DIR] [--dry-run] PACMAN_ARGS...
#
# PACMAN_ARGS are the sync operation's own arguments without -S/--sync (for
# example `-uu --needed base linux`); they are passed to `pacman -Sw
# --noconfirm`. Run as root, before the real transaction, with the same
# configuration: the files land in the cache the transaction reads.
#
# Pass 1 uses the configuration as it is: package caches (CacheServer, the
# live mirrors of ADR 0012) first, then the archive. pacman fetches a
# package's .sig only from the URL the package came from and never tries
# another server for it, so one mirror that has a package but no longer its
# signature fails the whole download. Pass 2 then downloads again with the
# same configuration minus every CacheServer line, in the file itself and in
# every file it includes (each file an Include glob names, and the files
# those include in turn): the archive alone, same date, same SigLevel.
# Files already downloaded are not fetched again. If pass 2 fails too, this
# exits with pacman's status and nothing has been installed.
#
# A transaction pacman refuses on its own (a dependency it cannot satisfy,
# one an upgrade would break) is not a download problem: pass 2 would fail
# the same way, so it is not tried, and pacman's reason is said. This is how
# a kernel update waits for NVIDIA's modules from [simurvan-nonfree]
# (ADR 0043): they depend on exactly one linux, so pacman refuses to move
# linux until modules for the new one are published, and nothing changes.
#
# --dry-run prints the archive-only configuration of pass 2 and exits.
# Shipped as /usr/share/simurvan/bin/pacman-fetch; packaging/pacman-fetch.sh in
# the repository.

set -Eeuo pipefail
shopt -s inherit_errexit

die() { printf 'pacman-fetch: %s\n' "$*" >&2; exit 1; }
say() { printf 'pacman-fetch: %s\n' "$*"; }

CONF=/etc/pacman.conf
ROOT=''
DRY=0
while (($#)); do
    case $1 in
        --config) CONF=${2:?--config needs a file}; shift 2 ;;
        --root) ROOT=${2:?--root needs a directory}; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        --) shift; break ;;
        *) break ;;
    esac
done
[[ -f $CONF ]] || die "$CONF does not exist"
((DRY)) || (($#)) || die "no packages or operation given (e.g. -uu, or package names)"
for a in "$@"; do
    case $a in
        -S* | --sync | --noconfirm | --config | --config=* | -w | --downloadonly | -y | --refresh | -[^-]*y*)
            die "do not pass $a: pacman-fetch adds -Sw --noconfirm, and syncing is the caller's step" ;;
    esac
done

PACMAN=${PACMAN:-pacman}
root_args=()
[[ -n $ROOT ]] && root_args=(--root "$ROOT")

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# The archive-only copy of CONF: CacheServer lines dropped, in CONF and in
# every file it includes, as pacman reads them: an Include value is a glob
# (pacman's glob(3): the matches in sorted order, and a pattern that matches
# nothing as written, which pacman then refuses as it would without us),
# and an included file's own Include lines are followed, at most 10 deep,
# pacman's own limit. An Include whose files hold a CacheServer, at any
# depth, becomes one Include per matched file, in the same order, each
# pointing at a copy without them; every other line is kept as it is. A
# configuration that names a path relative to a root (an installed system
# under /mnt) is read there, as pacman --root would not do for Include, so
# callers pass the real files.
#
# strip SRC DST DEPTH: writes DST; sets DROPPED=1 when SRC, or a file it
# includes, had a CacheServer line. SECTION follows the repository section
# as pacman does (a section begun in an included file goes on after its
# Include), and each section is marked in CACHED when it had a CacheServer
# line and in ARCHIVE when it kept a Server line, wherever in the section
# (any file, before or after the cache) that line is.
# matches PATTERN: the files PATTERN names, one per line, in the order
# pacman's glob(3) gives them: sorted in the locale's collation, as the
# shell's own pathname expansion sorts them (compgen -G does not sort).
matches() {
    local IFS=''
    local -a m
    shopt -s nullglob
    # shellcheck disable=SC2206  # the pattern is meant to be expanded, unsplit (IFS='')
    m=($1)
    shopt -u nullglob
    ((${#m[@]} == 0)) || printf '%s\n' "${m[@]}"
}
DROPPED=0 COPIES=0 SECTION=''
declare -A CACHED=() ARCHIVE=()
strip() {
    local src=$1 dst=$2 depth=$3 line key pattern f copy
    local outer_dropped
    local -a files lines
    ((depth <= 10)) || die "$src: Include nested more than 10 deep, as pacman refuses it"
    : >"$dst"
    while IFS= read -r line || [[ -n $line ]]; do
        # pacman reads a line only up to its first '#'.
        key=${line%%#*}
        if [[ $key =~ ^[[:space:]]*\[([^]]*)\][[:space:]]*$ ]]; then
            SECTION=${BASH_REMATCH[1]}
        fi
        if [[ $key =~ ^[[:space:]]*CacheServer[[:space:]]*= ]]; then
            DROPPED=1
            CACHED[$SECTION]=1
            continue
        fi
        [[ $key =~ ^[[:space:]]*Server[[:space:]]*= ]] && ARCHIVE[$SECTION]=1
        if [[ $key =~ ^[[:space:]]*Include[[:space:]]*=[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then
            pattern=${BASH_REMATCH[1]}
            files=()
            mapfile -t files < <(matches "$pattern")
            ((${#files[@]})) || files=("$pattern")
            outer_dropped=$DROPPED
            DROPPED=0
            lines=()
            for f in "${files[@]}"; do
                if [[ -f $f ]]; then
                    COPIES=$((COPIES + 1))
                    copy=$tmp/include.$COPIES
                    strip "$f" "$copy" $((depth + 1))
                    lines+=("Include = $copy")
                else
                    lines+=("Include = $f")
                fi
            done
            if ((DROPPED)); then
                printf '%s\n' "${lines[@]}" >>"$dst"
            else
                printf '%s\n' "$line" >>"$dst"
            fi
            DROPPED=$((outer_dropped | DROPPED))
            continue
        fi
        printf '%s\n' "$line" >>"$dst"
    done <"$src"
}

# archive_only: writes $tmp/pacman.conf; DROPPED says whether anything was
# left out.
archive_only() {
    local s
    strip "$CONF" "$tmp/pacman.conf" 0
    for s in "${!CACHED[@]}"; do
        [[ -n ${ARCHIVE[$s]:-} ]] || die "[$s] has only CacheServer lines: no archive to fall back to"
    done
}

archive_only
alt=$tmp/pacman.conf
if ((DRY)); then
    cat -- "$alt"
    for ((i = 1; i <= COPIES; i++)); do
        grep -qxF "Include = $tmp/include.$i" -- "$alt" "$tmp"/include.* || continue
        printf '\n# %s\n' "$tmp/include.$i"
        cat -- "$tmp/include.$i"
    done
    exit 0
fi

status=0
"$PACMAN" --config "$CONF" "${root_args[@]}" -Sw --noconfirm "$@" 2>"$tmp/pass1.err" || status=$?
cat -- "$tmp/pass1.err" >&2
if ((status == 0)); then
    say "downloaded (package caches, then the archive)"
    exit 0
fi
if refused=$(grep -E 'unable to satisfy dependency|breaks dependency|could not satisfy dependencies|conflicting dependencies' -- "$tmp/pass1.err"); then
    printf 'pacman-fetch: pacman refused the transaction itself, not the download: %s
' "$(grep -vE 'could not satisfy dependencies' <<<"$refused" | sed 's/^:: //' | paste -sd ';' -)" >&2
    if grep -qE "'linux=" <<<"$refused"; then
        printf 'pacman-fetch: a package built for one exact linux (NVIDIA'"'"'s modules from [simurvan-nonfree], ADR 0043) holds the kernel, and with it this update, until it is published for the new linux; nothing was installed
' >&2
    else
        printf 'pacman-fetch: nothing was installed
' >&2
    fi
    exit "$status"
fi
if ((!DROPPED)); then
    die "the download failed and $CONF names no package cache to leave out"
fi
say "the download failed; again from the archive only, without package caches"
status=0
"$PACMAN" --config "$alt" "${root_args[@]}" -Sw --noconfirm "$@" || status=$?
if ((status)); then
    printf 'pacman-fetch: the archive failed too (pacman exit %s); nothing was installed\n' "$status" >&2
    exit "$status"
fi
say "downloaded (archive only, after a package cache failed)"
