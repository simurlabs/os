#!/usr/bin/env bash
# Shared path checks for the privileged aarch64 build and rootfs scripts.

aarch64_path() {
    # Normalize without following symlinks; the checks below reject them.
    # These paths are also interpolated into pacman.conf.
    local path
    IFS= read -r -d '' path < <(realpath -z -ms -- "$1") || die "cannot resolve $1"
    [[ $path != *$'\n'* && $path != *$'\r'* ]] || die "invalid path: $path"
    printf '%s\n' "$path"
}

aarch64_check_dir() {
    local dir=${1:-/} role=${2:-leaf} meta uid mode
    # Check from / down so each entry is protected before examining it.
    if [[ $dir != / ]]; then
        aarch64_check_dir "${dir%/*}" parent
    fi
    [[ ! -L $dir && -d $dir ]] || die "expected a directory without symlinks: $dir"
    meta=$(stat -c '%u %a' -- "$dir") || die "cannot inspect $dir"
    read -r uid mode <<<"$meta"
    [[ $uid == 0 ]] || die "directory must be owned by root: $dir"
    # A root-owned sticky ancestor (such as /tmp) protects root-owned children
    # from replacement. The workspace itself must also prevent entry creation.
    if (( 8#$mode & 022 )) && { [[ $role != parent ]] || (( !(8#$mode & 01000) )); }; then
        die "directory is writable by group or others: $dir"
    fi
}

aarch64_check_repo() {
    local dir=$1 unsafe
    aarch64_check_dir "$dir"
    # Check directories before descending and stop at the first unsafe entry.
    # repo-add creates symlinks to the database files; neither find nor the
    # subsequent recursive chmod follows symlinks within the repository.
    unsafe=$(find -P "$dir" ! -type l \
        \( ! -uid 0 -o -perm /022 -o ! \( -type f -o -type d \) \) \
        -printf unsafe -quit) || die "cannot inspect repository: $dir"
    [[ -z $unsafe ]] || die "repository contains entries that are not root-controlled: $dir"
}
