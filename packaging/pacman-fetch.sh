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
# every file it includes: the archive alone, same date, same SigLevel. Files
# already downloaded are not fetched again. If pass 2 fails too, this exits
# with pacman's status and nothing has been installed.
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

# The archive-only copy of CONF: CacheServer lines dropped; every Include
# whose file has one points at a copy without them. A configuration that
# names a path relative to a root (an installed system under /mnt) is read
# there, as pacman --root would not do for Include, so callers pass the
# real files.
archive_only() {
    local line f n=0 out=$tmp/pacman.conf
    : >"$out"
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line =~ ^[[:space:]]*CacheServer[[:space:]]*= ]]; then
            continue
        fi
        if [[ $line =~ ^[[:space:]]*Include[[:space:]]*=[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]]; then
            f=${BASH_REMATCH[1]}
            if [[ -f $f ]] && grep -qE '^[[:space:]]*CacheServer[[:space:]]*=' -- "$f"; then
                n=$((n + 1))
                # grep -v exits 1 when nothing is left; that case is the die below.
                grep -vE '^[[:space:]]*CacheServer[[:space:]]*=' -- "$f" >"$tmp/include.$n" || true
                grep -qE '^[[:space:]]*Server[[:space:]]*=' -- "$tmp/include.$n" ||
                    die "$f has only CacheServer lines: no archive to fall back to"
                line="Include = $tmp/include.$n"
            fi
        fi
        printf '%s\n' "$line" >>"$out"
    done <"$CONF"
    printf '%s' "$out"
}

alt=$(archive_only)
if ((DRY)); then
    cat -- "$alt"
    for f in "$tmp"/include.*; do
        [[ -f $f ]] || continue
        printf '\n# %s\n' "$f"
        cat -- "$f"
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
if cmp -s -- "$alt" "$CONF" && ! compgen -G "$tmp/include.*" >/dev/null; then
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
