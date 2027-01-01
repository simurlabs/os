#!/bin/bash
# repo_hygiene_test.sh: no build leftovers in git (ADR 0027 decision 1).
# Refuses tracked Python wheels and bytecode, and any tracked file over
# 1 MiB outside docs/assets/ (pictures for the docs). A big file that must
# be in git is added to ALLOWED below with a reason.
# Also keeps docs/ISO.md's *Virtual machines* section true to the code:
# every GPU quirk the machine layer writes is named there, and so are the
# installer's memory and disk minimums and the watchdogs' waits.
set -euo pipefail
cd "$(dirname "$0")/.."
LIMIT=$((1024 * 1024))
# path patterns, e.g. 'docs/assets/*'
# - a theme's wallpapers: held to their own size, at most 4 MiB, by
#   tools/pictures.py (ADR 0422), so they can be saved at quality 92+ with
#   full-resolution colour (tests/pictures_test.sh); only the names that
#   check reads as pictures (<n>-<name>.jpg), so a hidden or stray copy
#   keeps the 1 MiB
ALLOWED=('themes/*/wallpapers/[0-9]*.jpg')
fail=0
while IFS= read -r -d '' f; do
    case "$f" in
    *.whl | *.pyc | */__pycache__/* | __pycache__/*)
        echo "FAIL: build leftover tracked: $f"
        fail=1
        continue
        ;;
    docs/assets/*) continue ;;
    esac
    for a in "${ALLOWED[@]}"; do
        # shellcheck disable=SC2053
        [[ $f == $a ]] && continue 2
    done
    [ -f "$f" ] || continue
    size=$(stat -c %s -- "$f")
    if [ "$size" -gt "$LIMIT" ]; then
        echo "FAIL: $f is $size bytes (over 1 MiB, outside docs/assets/)"
        fail=1
    fi
done < <(git ls-files -z)

# What the build scripts and workflows write into the checkout is ignored,
# so `git add -A` after a local ISO or package build never stages a 2 GB
# ISO or the packages (audit SH-18): iso/build.sh's default --out, the
# workflows' `out`, `pkgs` and promote.yml's `cut`, `locked`, `new.lock`,
# `verify.txt`, the downloaded `testing.db` and `stable.db`, and
# iso-e2e.yml's `iso-inputs.txt`. --no-index: tracked or not, the rule
# itself must match.
for f in out/simurvan-x86_64.iso out/simurvan-1-1-x86_64.pkg.tar.zst \
    out/simurvan-1-1-x86_64.pkg.tar.zst.sig pkgs/simurvan/x.pkg.tar.zst \
    cut/x.pkg.tar.zst locked/x.pkg.tar.zst.sig new.lock verify.txt \
    testing.db stable.db iso-inputs.txt simurvan.iso \
    iso/simurvan.iso x-1-1-any.pkg.tar.zst; do
    git check-ignore -q --no-index -- "$f" || { echo "FAIL: .gitignore does not ignore the build output $f"; fail=1; }
done
# ... and no source the build reads is ignored by those rules.
for f in packaging/channels/stable.lock packaging/channels/rc.lock packaging/aarch64.lock Cargo.lock \
    iso/build.sh packaging/simurvan/PKGBUILD; do
    git check-ignore -q --no-index -- "$f" && { echo "FAIL: .gitignore ignores the source $f"; fail=1; }
done

# docs/ISO.md, section "Virtual machines" (gap 14).
doc=docs/ISO.md
# One line, spaces squeezed: a phrase is found however the text wraps.
vm=$(sed -n '/^## Virtual machines$/,/^## /p' "$doc" | tr -s ' \n' '  ')
[ -n "$vm" ] || { echo "FAIL: $doc has no '## Virtual machines' section"; fail=1; }
quirks=$(grep -oP 'quirk\\t\K[a-z0-9_-]+' crates/simurvan-cli/src/machine.rs | sort -u)
[ -n "$quirks" ] || { echo "FAIL: no quirk found in machine.rs (has its format changed?)"; fail=1; }
for q in $quirks; do
    grep -qE "quirk ${q}([^A-Za-z0-9_-]|$)" <<<"$vm" || { echo "FAIL: GPU quirk '$q' (machine.rs) is not named in $doc's Virtual machines"; fail=1; }
done
gib() { # gib FILE CONST: the constant written as `N << 30`, in GiB
    grep -oP "pub const $2: u64 = \K[0-9]+(?= << 30;)" "$1"
}
want() { # want TEXT WHAT
    grep -qF -- "$1" <<<"$vm" || { echo "FAIL: $doc's Virtual machines does not say '$1' ($2)"; fail=1; }
}
mem=$(gib crates/simurvan-install-core/src/preflight.rs MIN_MEMORY)
disk=$(gib crates/simurvan-install-core/src/disks.rs MIN_SIZE)
if [ -z "$mem" ] || [ -z "$disk" ]; then
    echo "FAIL: MIN_MEMORY or MIN_SIZE not found as 'N << 30'"
    fail=1
else
    want "| Memory | $mem GiB at least" "MIN_MEMORY"
    want "| Disk | $disk GiB at least" "MIN_SIZE"
fi
gw=$(grep -oP '^WAIT=\$\{SIMURVAN_GREETER_WAIT:-\K[0-9]+' system/usr/share/simurvan/bin/greeter)
sw=$(grep -oP '^WAIT=\$\{SIMURVAN_SHELL_WAIT:-\K[0-9]+' system/usr/share/simurvan/bin/shell-watch)
want "within ${gw:-?} s" "the login screen's watchdog, bin/greeter"
want "${sw:-?} s after the desktop starts" "the shell's watchdog, bin/shell-watch"

[ "$fail" = 0 ] && echo "PASS: repository hygiene"
exit "$fail"
