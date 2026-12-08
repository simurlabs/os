# shellcheck shell=bash
# tamper FILE OFFSET: change FILE in place, same size, at exactly one byte,
# OFFSET, to a value it did not have (the byte with every bit flipped).
#
# Writing a fixed value (printf '\x55' | dd ...) leaves the file unchanged
# whenever that byte already holds the value: about one build in 256 for
# a compressed package or database, whose bytes change with every build
# (makepkg stamps the build time). The signed repository test then saw
# pacman install a package it believed it had changed (CI run 48101533170,
# PR A of ADR 0068 kernels). Sourced by tests/repo_test.sh; checked by
# tests/tamper_test.sh.
tamper() {
    local f=$1 off=$2 b
    [[ -f $f && $off =~ ^[0-9]+$ ]] || { echo "tamper: no file $f, or $off is not an offset" >&2; return 2; }
    b=$(od -An -tu1 -j "$off" -N1 -- "$f" | tr -d ' \n')
    [[ $b =~ ^[0-9]+$ ]] || { echo "tamper: $f has no byte at offset $off" >&2; return 1; }
    # shellcheck disable=SC2059  # the format is the octal escape of the new byte
    printf "\\$(printf '%03o' $((b ^ 0xff)))" | dd of="$f" bs=1 seek="$off" conv=notrunc status=none
}
