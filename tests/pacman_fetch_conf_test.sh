#!/usr/bin/env bash
# simurvan:lane arch
# packaging/pacman-fetch.sh's archive-only configuration (ADR 0019) for the
# ways pacman reaches a CacheServer line: an Include whose value is a glob,
# an included file that includes another, a comment after the value. Pass 2
# must reach no CacheServer at all and keep every other line, in pacman's
# order. pacman is a stand-in here (PACMAN=): it reads the configuration
# the way pacman does (globs, sorted; nested includes) and fails pass 1 as a
# mirror without a .sig does, so this runs anywhere, without root;
# tests/pacman_fetch_test.sh runs the real pacman in CI's Arch container.
# shellcheck disable=SC2016  # $repo is pacman's, written as it is
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
FETCH=$ROOT/packaging/pacman-fetch.sh
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, with pattern in its output
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
expect_out() { # expect_out <name> <pattern> <cmd...>: must succeed, with pattern in its output
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) && grep -qE -- "$pat" <<<"$out"; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}

command -v python3 >/dev/null || { echo "missing: python3"; exit 1; }
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT

# What pacman reads from a configuration: every line up to its '#', with
# each Include replaced by the files it names (glob(3), sorted; a pattern
# that matches nothing as written), followed into those files.
cat >"$w/flatten.py" <<'PY'
import glob, os, re, sys
def flat(path, depth=0):
    if depth > 10:
        sys.exit("nested too deep")
    out = []
    with open(path) as f:
        for raw in f:
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            m = re.match(r"Include\s*=\s*(.*\S)\s*$", line)
            if m:
                files = sorted(glob.glob(m.group(1))) or [m.group(1)]
                for name in files:
                    if not os.path.isfile(name):
                        sys.exit(f"could not read {name}")
                    out += flat(name, depth + 1)
            else:
                out.append(re.sub(r"\s*=\s*", " = ", line, count=1))
    return out
print("\n".join(flat(sys.argv[1])))
PY
flatten() { python3 "$w/flatten.py" "$1"; }

# The stand-in for pacman: `--config FILE ... -Sw --noconfirm ...`. A
# configuration that reaches a CacheServer fails, as pass 1 does on a
# mirror that lost a .sig; one that reaches none succeeds and leaves what
# it read in $w/read.
cat >"$w/pacman" <<EOF
#!/usr/bin/env bash
set -u
conf=''
while ((\$#)); do case \$1 in --config) conf=\$2; shift 2 ;; *) shift ;; esac; done
python3 "$w/flatten.py" "\$conf" >"$w/read" || exit 1
if grep -q '^CacheServer' "$w/read"; then
    echo "error: failed retrieving file 'beta-2.0-1-any.pkg.tar.zst.sig' from mirror : The requested URL returned error: 404" >&2
    exit 1
fi
exit 0
EOF
chmod +x "$w/pacman"
export PACMAN=$w/pacman

conf_head() { # pacman.conf's options, then [t]: what follows is the repository's
    printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n\n[t]\n'
}
# The original configuration as pacman reads it, CacheServer lines left out:
# exactly what pass 2 must read.
want() { flatten "$1" | grep -v '^CacheServer'; }
pass2_reads_the_archive_only() { # CONF
    local conf=$1 alt
    alt=$(bash "$FETCH" --config "$conf" --dry-run) || return 1
    ! grep -qE '^[[:space:]]*CacheServer' <<<"$alt" || { echo "CacheServer in the top file"; return 1; }
    bash "$FETCH" --config "$conf" beta >"$w/out" 2>&1 || { cat "$w/out"; return 1; }
    grep -q 'archive only, after a package cache failed' "$w/out" || { cat "$w/out"; return 1; }
    diff <(want "$conf") "$w/read"
}

# 1. An Include whose value is a glob: two lists, the first with a cache.
mkdir -p "$w/lists"
printf 'CacheServer = http://cache.invalid/$repo\nServer = http://archive.invalid/a/$repo\n' >"$w/lists/10-snapshot.list"
printf 'Server = http://archive.invalid/b/$repo\n' >"$w/lists/20-extra.list"
{ conf_head; printf 'Include = %s/lists/*.list\n' "$w"; } >"$w/glob.conf"
check "a glob Include: pass 2 reads every list, no cache, in pacman's order" pass2_reads_the_archive_only "$w/glob.conf"
check "a glob Include: the second list is still read" grep -qxF 'Server = http://archive.invalid/b/$repo' "$w/read"

# 2. A file included by an included file.
printf 'CacheServer = http://cache.invalid/$repo\nServer = http://archive.invalid/n/$repo\n' >"$w/inner"
printf '# repositories\nSigLevel = Required\nInclude = %s/inner\n' "$w" >"$w/outer"
{ conf_head; printf 'Include = %s/outer\n' "$w"; } >"$w/nested.conf"
check "a nested Include: pass 2 reaches no cache and keeps the outer file's lines" pass2_reads_the_archive_only "$w/nested.conf"
check "a nested Include: the outer file's own line is kept" grep -qxF 'SigLevel = Required' "$w/read"

# 3. Both, a comment after the value, and a cache in the top file too.
mkdir -p "$w/inc.d"
printf 'Include = %s/inner\n' "$w" >"$w/inc.d/a.conf"
printf 'Server = http://archive.invalid/c/$repo\nCacheServer = http://cache2.invalid/$repo\n' >"$w/inc.d/b.conf"
{ conf_head; printf 'CacheServer = http://top.invalid/$repo\nInclude = %s/inc.d/*.conf # the lists\n' "$w"; } >"$w/both.conf"
check "a glob of nested Includes with a comment: no cache anywhere" pass2_reads_the_archive_only "$w/both.conf"

# 4. Lines that reach no cache are kept as written; the originals are untouched.
{ conf_head; printf 'Include = %s/lists/20-*.list\nInclude = %s/outer\n' "$w" "$w"; } >"$w/mixed.conf"
alt=$(bash "$FETCH" --config "$w/mixed.conf" --dry-run)
check "an Include with no cache under it is kept as written" grep -qxF "Include = $w/lists/20-*.list" <<<"$alt"
check "an Include with a cache under it points at a copy" bash -c "! grep -qxF 'Include = $w/outer' <<<\"\$1\"" _ "$alt"
check "the originals keep their caches" grep -q '^CacheServer' "$w/inner" "$w/lists/10-snapshot.list" "$w/inc.d/b.conf"
check "the original configuration is unchanged" grep -qxF "Include = $w/lists/*.list" "$w/glob.conf"

# 5. No cache reached anywhere: nothing to leave out, said so; the
# configuration is pass 2's as it is.
{ conf_head; printf 'Include = %s/lists/20-*.list\n' "$w"; } >"$w/nocache.conf"
check "no cache: the dry run is the configuration itself" diff <(bash "$FETCH" --config "$w/nocache.conf" --dry-run) "$w/nocache.conf"
printf '#!/bin/sh\necho "error: failed retrieving file x" >&2\nexit 1\n' >"$w/pacman-down"
chmod +x "$w/pacman-down"
refuse "no cache reached: says there is none to leave out" "names no package cache" \
    env PACMAN="$w/pacman-down" bash "$FETCH" --config "$w/nocache.conf" beta

# 6. Only caches under a nested or glob Include: no archive to fall back to.
printf 'CacheServer = http://cache.invalid/$repo\n' >"$w/only-cache"
printf 'Include = %s/only-cache\n' "$w" >"$w/outer-only"
{ conf_head; printf 'Include = %s/outer-only\n' "$w"; } >"$w/onlycache.conf"
refuse "a nested list with only caches has no fallback" "no archive to fall back to" \
    bash "$FETCH" --config "$w/onlycache.conf" --dry-run

# 7. A pattern that matches nothing stays as written (pacman refuses it
# itself); an Include loop stops at pacman's depth.
{ conf_head; printf 'Include = %s/none/*.list\nInclude = %s/lists/*.list\n' "$w" "$w"; } >"$w/missing.conf"
alt=$(bash "$FETCH" --config "$w/missing.conf" --dry-run)
check "a pattern that matches nothing is kept as written" grep -qxF "Include = $w/none/*.list" <<<"$alt"
printf 'Include = %s/loop\nCacheServer = http://cache.invalid/$repo\n' "$w" >"$w/loop"
{ conf_head; printf 'Include = %s/loop\n' "$w"; } >"$w/loop.conf"
refuse "an Include loop is refused, as pacman does" "nested more than 10 deep" \
    bash "$FETCH" --config "$w/loop.conf" --dry-run

# 8. Glob matches made in the reverse of their sorted order (a directory
# that lists them as made would hand them back unsorted): the copies are
# included in pacman's sorted order all the same.
mkdir -p "$w/rev"
printf 'CacheServer = http://cache.invalid/z/$repo\nServer = http://archive.invalid/z/$repo\n' >"$w/rev/z.list"
printf 'CacheServer = http://cache.invalid/m/$repo\nServer = http://archive.invalid/m/$repo\n' >"$w/rev/m.list"
printf 'CacheServer = http://cache.invalid/a/$repo\nServer = http://archive.invalid/a/$repo\n' >"$w/rev/a.list"
{ conf_head; printf 'Include = %s/rev/*.list\n' "$w"; } >"$w/rev.conf"
check "a glob whose files were made out of order: pass 2 reads them in pacman's order" pass2_reads_the_archive_only "$w/rev.conf"

# 9. A repository's archive need not be in the file that holds its cache:
# an included cache-only list, then the Server line of the file that
# includes it, or of the section in the configuration itself, before or
# after the Include.
printf 'Include = %s/only-cache\nServer = http://archive.invalid/after/$repo\n' "$w" >"$w/outer-then-server"
{ conf_head; printf 'Include = %s/outer-then-server\n' "$w"; } >"$w/later.conf"
check "a cache-only list whose including file names the archive after it" pass2_reads_the_archive_only "$w/later.conf"
{ conf_head; printf 'Include = %s/only-cache\nServer = http://archive.invalid/top/$repo\n' "$w"; } >"$w/top-after.conf"
check "a cache-only list, then the section's own Server line" pass2_reads_the_archive_only "$w/top-after.conf"
{ conf_head; printf 'Server = http://archive.invalid/top/$repo\nInclude = %s/only-cache\n' "$w"; } >"$w/top-before.conf"
check "the section's own Server line, then a cache-only list" pass2_reads_the_archive_only "$w/top-before.conf"
# Another section's archive is not this one's.
{ conf_head; printf 'Include = %s/only-cache\n\n[u]\nServer = http://archive.invalid/u/$repo\n' "$w"; } >"$w/other.conf"
refuse "another section's Server line is no fallback for a cache-only one" '\[t\] has only CacheServer lines' \
    bash "$FETCH" --config "$w/other.conf" --dry-run

printf 'pacman-fetch conf: %d pass, %d fail\n' "$PASS" "$FAIL"
((FAIL == 0))
