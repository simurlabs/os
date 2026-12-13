# shellcheck shell=bash
# Limine's hash chain on the ISO (ADR 0147): the BLAKE2b of every file
# limine.conf names (`path#hash`, Limine's CONFIG.md "Paths"), and the
# BLAKE2b of limine.conf itself, enrolled into the EFI binary by
# `limine enroll-config` (USAGE.md "Secure Boot"). Sourced by
# iso/limine-iso.sh, iso/build.sh and the tests; needs b2sum (coreutils),
# grep, dd and cmp.
#
# limine enroll-config writes the 128 hex digits of the config's BLAKE2b
# right after the marker below in the binary (128 zeros: nothing enrolled);
# Limine refuses to start (a panic) when the config it reads hashes
# otherwise, and when a file it loads does not match the hash its path
# names (hash_mismatch_panic, yes by default).

LIMINE_B2_MARK='++CONFIG_B2SUM_SIGNATURE++'
# What a binary holds with no config enrolled (for the scripts that source this).
# shellcheck disable=SC2034
LIMINE_B2_NONE=$(printf '%0128d' 0)

# limine_b2 FILE: the BLAKE2b-512 of FILE, 128 lowercase hex digits.
limine_b2() {
    local h
    h=$(b2sum -- "$1") || return 1
    h=${h%% *}
    [[ $h =~ ^[0-9a-f]{128}$ ]] || return 1
    printf '%s\n' "$h"
}

# limine_b2_at EFI: the byte offset of the enrolled hash in a Limine EFI
# binary (right after its one marker). Fails unless the marker is there
# exactly once, with 128 bytes after it.
limine_b2_at() {
    local offs size
    offs=$(LC_ALL=C grep -obUaF -- "$LIMINE_B2_MARK" "$1" | cut -d: -f1) || return 1
    [[ $offs =~ ^[0-9]+$ ]] || return 1
    size=$(stat -c %s -- "$1") || return 1
    ((offs + ${#LIMINE_B2_MARK} + 128 <= size)) || return 1
    printf '%s\n' $((offs + ${#LIMINE_B2_MARK}))
}

# limine_enrolled EFI: the config hash enrolled in EFI (128 zeros: none).
limine_enrolled() {
    local at h
    at=$(limine_b2_at "$1") || return 1
    h=$(dd if="$1" bs=1 skip="$at" count=128 status=none) || return 1
    [[ $h =~ ^[0-9a-fA-F]{128}$ ]] || return 1
    printf '%s\n' "${h,,}"
}

# limine_same_but_enrolled A B: A and B are the same binary but for the
# 128 bytes of the enrolled hash (an enrolled copy of a pinned binary).
limine_same_but_enrolled() {
    local at bt end
    at=$(limine_b2_at "$1") && bt=$(limine_b2_at "$2") && ((at == bt)) || return 1
    [[ $(stat -c %s -- "$1") == "$(stat -c %s -- "$2")" ]] || return 1
    end=$((at + 128))
    cmp -s -n "$at" -- "$1" "$2" && cmp -s -i "$end" -- "$1" "$2"
}

# limine_conf_pinned CONF ROOT: every file CONF names (each path,
# module_path and wallpaper, a `boot():/` resource) carries a #BLAKE2b
# suffix, and each is the hash of that file under ROOT. Prints what is
# wrong and fails; prints the number of files checked otherwise.
limine_conf_pinned() {
    local conf=$1 root=$2 line key res file want have n=0 bad=0
    while IFS= read -r line; do
        [[ $line =~ ^[[:space:]]*(path|module_path|kernel_path|wallpaper|dtb_path|global_dtb|image_path|font_path):[[:space:]]*(.*)$ ]] || continue
        key=${BASH_REMATCH[1]} res=${BASH_REMATCH[2]}
        res=${res%"${res##*[![:space:]]}"}
        n=$((n + 1))
        if [[ $res != 'boot():/'*'#'* ]]; then
            printf 'limine.conf: %s %s has no #blake2b\n' "$key" "$res"
            bad=1
            continue
        fi
        file=${res#boot():/} want=${file##*#} file=${file%#*}
        if [[ ! $want =~ ^[0-9a-f]{128}$ ]]; then
            printf 'limine.conf: %s %s: the hash is not 128 lowercase hex digits\n' "$key" "$file"
            bad=1
        elif [[ ! -f $root/$file ]]; then
            printf 'limine.conf: %s %s is not there\n' "$key" "$file"
            bad=1
        elif ! have=$(limine_b2 "$root/$file") || [[ $have != "$want" ]]; then
            printf 'limine.conf: %s %s has BLAKE2b %s, the config names %s\n' "$key" "$file" "${have:-none}" "$want"
            bad=1
        fi
    done <"$conf"
    ((n > 0)) || { printf 'limine.conf names no file\n'; return 1; }
    ((bad == 0)) || return 1
    printf '%d\n' "$n"
}
