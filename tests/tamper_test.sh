#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and in the lines of repo_test.sh
# tests/tamper.sh, the one-byte change tests/repo_test.sh makes to a signed
# package and to the signed database before it checks pacman refuses them:
# the file must really change, at exactly that byte, whatever the byte was
# (CI run 48101533170: a fixed 0x55 written over a byte that was already
# 0x55 changed nothing, and pacman rightly installed the package). And
# repo_test.sh changes its files with it, and checks they changed, before
# asking pacman. No root.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
# shellcheck source=tamper.sh
source "$ROOT/tests/tamper.sh" || { echo "FAIL tests/tamper.sh"; exit 1; }
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT

# A file of N bytes, B at offset OFF, every other byte 0x00.
mkfile() { # mkfile <file> <size> <offset> <byte 0-255>
    head -c "$2" /dev/zero >"$1"
    # shellcheck disable=SC2059
    printf "\\$(printf '%03o' "$4")" | dd of="$1" bs=1 seek="$3" conv=notrunc status=none
}
byte_at() { od -An -tu1 -j "$2" -N1 -- "$1" | tr -d ' \n'; }
one_byte_changed() { # one_byte_changed <before> <after> <offset>: only that byte differs (cmp -l counts from 1)
    local d at
    d=$(cmp -l -- "$1" "$2")
    read -r at _ <<<"$d"
    [[ $(stat -c %s -- "$1") == "$(stat -c %s -- "$2")" && $(wc -l <<<"$d") == 1 && $at == $(($3 + 1)) ]]
}

# The case CI hit: the package's byte at 4096 already 0x55.
mkfile "$w/pkg" 8192 4096 85
cp -- "$w/pkg" "$w/pkg.good"
check "tamper succeeds" tamper "$w/pkg" 4096
check "a byte that was already 0x55 is changed" one_byte_changed "$w/pkg.good" "$w/pkg" 4096
check "to 0xaa" test "$(byte_at "$w/pkg" 4096)" = 170
# The database's offset, already 0x55.
mkfile "$w/db" 200 64 85
cp -- "$w/db" "$w/db.good"
tamper "$w/db" 64
check "the database's byte at 64, already 0x55, is changed" one_byte_changed "$w/db.good" "$w/db" 64

# Every value the byte can hold, the first and the last byte too.
bad=()
for v in {0..255}; do
    for off in 0 100 299; do
        mkfile "$w/f" 300 "$off" "$v"
        cp -- "$w/f" "$w/f.good"
        tamper "$w/f" "$off" && one_byte_changed "$w/f.good" "$w/f" "$off" &&
            [[ $(byte_at "$w/f" "$off") == $((v ^ 255)) ]] || bad+=("$v@$off")
    done
done
check "every byte value, at the start, middle and end, becomes another (wrong: ${bad[*]:-none})" test ${#bad[@]} -eq 0

# Past the end: refused, nothing written, the file not grown.
export -f tamper
mkfile "$w/s" 100 0 1
cp -- "$w/s" "$w/s.good"
check "tamper is there for bash -c" bash -c 'declare -F tamper >/dev/null'
check "an offset past the end is refused" bash -c 'tamper "$1" 100 2>/dev/null; (($? == 1))' _ "$w/s"
check "and leaves the file as it was" cmp -s -- "$w/s" "$w/s.good"
check "a missing file is refused" bash -c 'tamper "$1/none" 0 2>/dev/null; (($? == 2))' _ "$w"

# repo_test.sh changes the package and the database with tamper, checks the
# change before asking pacman, and writes no fixed byte over them.
rt=$ROOT/tests/repo_test.sh
check "repo_test.sh sources tests/tamper.sh" grep -qE '^source "\$ROOT/tests/tamper\.sh"' "$rt"
check "repo_test.sh tampers with the package at 4096" grep -qxF 'tamper "$pkg" 4096' "$rt"
check "repo_test.sh tampers with the database at 64" grep -qxF 'tamper "$repo/$REPO_NAME.db.tar.gz" 64' "$rt"
check "repo_test.sh writes no fixed byte with dd" bash -c '! grep -nE "printf .*\| *dd .*seek=" "$1"' _ "$rt"
# Each tamper is followed by its check, before the refusal it proves.
order=$(grep -nE '^tamper |^check "the (package|database) is changed|^refuse "a changed (package|database)' "$rt" | cut -d: -f2- | cut -c1-40)
want='tamper "$pkg" 4096
check "the package is changed, at one by
refuse "a changed package is refused" pa
tamper "$repo/$REPO_NAME.db.tar.gz" 64
check "the database is changed, at one b
refuse "a changed database is refused" p'
check "each change is checked before pacman is asked to refuse it" test "$order" = "$want"
check "the changed package is checked to be the one pacman installs" \
    grep -qF 'check "the package changed is the one pacman installs"' "$rt"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
