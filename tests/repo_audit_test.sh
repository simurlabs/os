#!/usr/bin/env bash
# The audit of what the simurvan repositories serve (packaging/repo-audit.sh,
# release step R1) against stand-in repositories signed with a throwaway
# key, served over file://: a whole, signed, current channel passes, and
# every way a published channel can be wrong is a failure that names it:
#
# - channel testing-nonfree ([simurvan-nonfree], ADR 0043): a database or a
#   package not signed by the key, a package that is not the file the
#   database names, a half set, a stranger, a version that is not its
#   recipe's, modules depending on another linux, module files under
#   another kernel's directory; and, as namcap would look at what makepkg
#   made, a package without its license file, user space without its
#   modprobe file or a service the table's 580 row enables;
# - channel testing ([simurvan]): a nonfree package or a LicenseRef-*
#   license in it, a recipe's package missing or at another version;
# - table: each x86_64 row of the real hardware table resolved through a
#   stand-in pacman, each package that depends on linux checked for its
#   modules' kernel, nonfree packages from [simurvan-nonfree] only; a row
#   pacman cannot resolve and modules for another kernel fail.
#
# And the workflows that publish and test (.github/workflows/, read with
# PyYAML): no expression is pasted into a step's shell text (audit SH-14);
# writers that share a concurrency group queue, none cancels another's
# waiting run (audit SH-15); a checkout leaves no token in .git/config
# unless its job pushes with git, and only the jobs that publish hold a
# write token (audit SH-7); every action runs at a commit SHA Dependabot
# keeps current, and no job installs from a partial sync (audit SH-20);
# every container runs at an image digest (audit SH-16).
#
# Needs bash, coreutils, tar with zstd, gpg, curl, python3 (tomllib); no
# root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
AUDIT=$ROOT/packaging/repo-audit.sh
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 15 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, saying pattern
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 15 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
fails() { ! "$@"; }

W=$(mktemp -d /tmp/repo-audit-test.XXXXXX)
trap 'gpgconf --homedir "$W/signer" --kill all >/dev/null 2>&1; gpgconf --homedir "$W/other" --kill all >/dev/null 2>&1; gpgconf --homedir "$W/expired" --kill all >/dev/null 2>&1; rm -rf -- "$W"' EXIT
mkdir -p "$W/srv" "$W/bin"

# ------------------------------------------------------------ two keys
newkey() { # newkey DIR: a throwaway signing key; prints its fingerprint
    install -d -m700 "$1"
    GNUPGHOME=$1 gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
        --quick-gen-key "repo audit test <t@invalid>" ed25519 sign never >/dev/null 2>&1 || return 1
    GNUPGHOME=$1 gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }'
}
FPR=$(newkey "$W/signer") || { echo "cannot make a throwaway key"; exit 1; }
newkey "$W/other" >/dev/null || { echo "cannot make a second throwaway key"; exit 1; }
GNUPGHOME=$W/signer gpg --batch --armor --export "$FPR" >"$W/key.asc"
sign() { GNUPGHOME=${2:-$W/signer} gpg --batch --yes --quiet --detach-sign -o "$1.sig" -- "$1"; }

# --------------------------------------------------------- the recipes
rv() { # rv RECIPE: its pkgver-pkgrel
    # shellcheck disable=SC2016
    bash -c 'source "$1" >/dev/null 2>&1; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$ROOT/packaging/$1/PKGBUILD"
}
LINUX=7.3.6.arch1-1 REL=7.3.6-arch1-1
NV=$(rv nvidia-580xx) NVU=$(rv nvidia-580xx-utils)

# mkpkg DIR NAME VER ARCH LICENSE DEPENDS(comma) FILE...: a package file
# with its .PKGINFO and empty files, signed (SIGNER=other: by another key).
mkpkg() {
    local dir=$1 name=$2 ver=$3 arch=$4 lic=$5 deps=$6 d f
    shift 6
    f=$name-$ver-$arch.pkg.tar.zst
    d=$(mktemp -d "$W/pkg.XXXXXX")
    {
        printf 'pkgname = %s\npkgver = %s\narch = %s\nlicense = %s\n' "$name" "$ver" "$arch" "$lic"
        tr ',' '\n' <<<"$deps" | sed '/^$/d; s/^/depend = /'
    } >"$d/.PKGINFO"
    local x files=()
    for x in "$@"; do [[ -n $x ]] && files+=("$x"); done
    for x in "${files[@]}"; do install -D -m644 /dev/null "$d/$x"; done
    (cd "$d" && tar --zstd -cf "$dir/$f" .PKGINFO "${files[@]}")
    rm -rf -- "$d"
    if [[ ${SIGNER:-} == other ]]; then sign "$dir/$f" "$W/other"; else sign "$dir/$f"; fi
}
# mkdb DIR NAME: the database (and file list) of every package in DIR,
# signed; LICENSE and DEPENDS read from each .PKGINFO.
mkdb() {
    local dir=$1 db=$2 t f info n v
    t=$(mktemp -d "$W/db.XXXXXX")
    for f in "$dir"/*.pkg.tar.zst; do
        [[ -e $f ]] || continue
        info=$(tar --zstd -xOf "$f" .PKGINFO)
        n=$(awk -F' = ' '$1 == "pkgname" { print $2 }' <<<"$info")
        v=$(awk -F' = ' '$1 == "pkgver" { print $2 }' <<<"$info")
        mkdir -p "$t/$n-$v"
        {
            printf '%%FILENAME%%\n%s\n\n%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n' "${f##*/}" "$n" "$v"
            printf '%%CSIZE%%\n%s\n\n%%SHA256SUM%%\n%s\n\n' "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)"
            printf '%%LICENSE%%\n%s\n\n' "$(awk -F' = ' '$1 == "license" { print $2 }' <<<"$info")"
            printf '%%DEPENDS%%\n'
            awk -F' = ' '$1 == "depend" { print $2 }' <<<"$info"
            printf '\n'
        } >"$t/$n-$v/desc"
    done
    (cd "$t" && tar -czf "$dir/$db.db" -- *)
    cp "$dir/$db.db" "$dir/$db.files"
    rm -rf -- "$t"
    sign "$dir/$db.db"
    sign "$dir/$db.files"
}
UTILS=()
A() { env AUDIT_REPO_URL="file://$W/srv" AUDIT_KEYRING="$W/key.asc" AUDIT_KEY_FPR="$FPR" AUDIT_LINUX="$LINUX" PATH="$W/bin:$PATH" bash "$AUDIT" "$@"; }

# ----------------------------------------------------- testing-nonfree
NF=$W/srv/testing-nonfree
mods=("usr/lib/modules/$REL/extramodules/nvidia.ko.zst" "usr/lib/modules/$REL/extramodules/nvidia-drm.ko.zst")
utils=(usr/share/licenses/nvidia-580xx-utils/LICENSE usr/lib/modprobe.d/nvidia-580xx-utils.conf
    usr/share/glvnd/egl_vendor.d/10_nvidia.json usr/lib/gbm/nvidia-drm_gbm.so usr/share/vulkan/icd.d/nvidia_icd.json
    usr/lib/systemd/system/nvidia-hibernate.service usr/lib/systemd/system/nvidia-resume.service usr/lib/systemd/system/nvidia-suspend.service)
nonfree_set() { # nonfree_set [MODULE DEPENDS] [MODULE FILES...]
    rm -rf -- "$NF"
    mkdir -p "$NF"
    local deps=${1:-linux=$LINUX,nvidia-580xx-utils=${NVU%-*}}
    shift || true
    (($#)) || set -- "${mods[@]}"
    mkpkg "$NF" nvidia-580xx "$NV" x86_64 LicenseRef-NVIDIA "$deps" "$@" usr/share/licenses/nvidia-580xx/LICENSE
    mkpkg "$NF" nvidia-580xx-utils "$NVU" x86_64 LicenseRef-NVIDIA libglvnd,egl-wayland usr/lib/libnvidia-glcore.so "${UTILS[@]:-${utils[@]}}"
}
nonfree_set
mkdb "$NF" simurvan-nonfree
check "a whole set, signed, for the snapshot's linux: passes" A channel testing-nonfree
A channel testing-nonfree >"$W/out" 2>&1
check "it says each package is the database's and signed by the key" bash -c "[[ \$(grep -c 'is the database.s (SHA-256 and size)' '$W/out') == 2 && \$(grep -c 'is signed by $FPR' '$W/out') == 4 ]]"
check "it says the user space has what the 580 row relies on" grep -q 'nvidia-580xx-utils has its EGL, GBM and Vulkan files, its modprobe file and the row.s services (nvidia-hibernate.service nvidia-resume.service nvidia-suspend.service)' "$W/out"
check "it says the modules' linux and kernel" bash -c "grep -q 'depends on exactly the snapshot.s linux=$LINUX' '$W/out' && grep -q 'nvidia-580xx.s 2 modules are for $REL' '$W/out'"

nonfree_set "linux=7.3.5.arch1-1,nvidia-580xx-utils=${NVU%-*}"
mkdb "$NF" simurvan-nonfree
refuse "modules depending on another linux" 'nvidia-580xx depends on linux=7.3.5.arch1-1 but the snapshot.s linux is 7.3.6.arch1-1' A channel testing-nonfree

nonfree_set "" usr/lib/modules/7.3.5-arch1-1/extramodules/nvidia.ko.zst
mkdb "$NF" simurvan-nonfree
refuse "module files under another kernel's directory" 'has modules outside /usr/lib/modules/7.3.6-arch1-1/' A channel testing-nonfree

nonfree_set "linux=$LINUX,nvidia-580xx-utils=1.0"
mkdb "$NF" simurvan-nonfree
refuse "modules not depending on the published user space" "does not depend on the published nvidia-580xx-utils=${NVU%-*}" A channel testing-nonfree

UTILS=("${utils[@]/usr\/lib\/systemd\/system\/nvidia-resume.service/}")
nonfree_set
mkdb "$NF" simurvan-nonfree
refuse "user space without a service the table's 580 row enables" "nvidia-580xx-utils lacks nvidia-resume.service, which the table.s 580 row enables" A channel testing-nonfree
UTILS=("${utils[@]/usr\/lib\/modprobe.d\/nvidia-580xx-utils.conf/}")
nonfree_set
mkdb "$NF" simurvan-nonfree
refuse "user space without its modprobe file (nouveau first)" 'nvidia-580xx-utils has no usr/lib/modprobe.d/nvidia-580xx-utils.conf' A channel testing-nonfree
UTILS=("${utils[@]/usr\/share\/licenses\/nvidia-580xx-utils\/LICENSE/}")
nonfree_set
mkdb "$NF" simurvan-nonfree
refuse "a package without its license file" 'nvidia-580xx-utils carries no usr/share/licenses/nvidia-580xx-utils/LICENSE' A channel testing-nonfree
UTILS=()

nonfree_set
rm -f "$NF"/nvidia-580xx-utils-*
mkdb "$NF" simurvan-nonfree
refuse "a half set" 'nvidia-580xx-utils is not published' A channel testing-nonfree

nonfree_set
mkpkg "$NF" stranger 1-1 x86_64 LicenseRef-X ""
mkdb "$NF" simurvan-nonfree
refuse "a stranger in [simurvan-nonfree]" 'stranger is not one of NONFREE_PACKAGES' A channel testing-nonfree

nonfree_set
rm -f "$NF"/nvidia-580xx-[0-9]*
mkpkg "$NF" nvidia-580xx "${NV%-*}-99" x86_64 LicenseRef-NVIDIA "linux=$LINUX,nvidia-580xx-utils=${NVU%-*}" "${mods[@]}"
mkdb "$NF" simurvan-nonfree
refuse "a version that is not its recipe's" "nvidia-580xx is ${NV%-*}-99, but its recipe builds $NV" A channel testing-nonfree

nonfree_set
mkdb "$NF" simurvan-nonfree
printf 'x' >>"$NF/nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst"
refuse "a package that is not the file the database names" "nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst is not the file the database names" A channel testing-nonfree

nonfree_set
SIGNER=other mkpkg "$NF" nvidia-580xx-utils "$NVU" x86_64 LicenseRef-NVIDIA libglvnd usr/lib/x.so
mkdb "$NF" simurvan-nonfree
refuse "a package signed by another key" "nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst has no good signature by $FPR" A channel testing-nonfree

# What pacman refuses though gpgv exits 0 or prints a VALIDSIG (audit
# RV-CI-6): a package signed by a key that has since expired (made and used
# on 2020-01-01 for one day, faked-system-time, then trusted beside the
# signer), and a .sig holding a good signature and a second one.
install -d -m700 "$W/expired"
echo 'faked-system-time 20200101T120000!' >"$W/expired/gpg.conf"
GNUPGHOME=$W/expired gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
    --quick-gen-key "repo audit test, expired <t@invalid>" ed25519 sign 1d >/dev/null 2>&1
EXP=$(GNUPGHOME=$W/expired gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
rm "$W/expired/gpg.conf"
{ cat "$W/key.asc"; GNUPGHOME=$W/expired gpg --batch --armor --export "$EXP" 2>/dev/null; } >"$W/keys.asc"
A2() { env AUDIT_REPO_URL="file://$W/srv" AUDIT_KEYRING="$W/keys.asc" AUDIT_KEY_FPR="$FPR $EXP" AUDIT_LINUX="$LINUX" PATH="$W/bin:$PATH" bash "$AUDIT" "$@"; }
nonfree_set
mkdb "$NF" simurvan-nonfree
check "both keys trusted, every file signed by the one that has not expired: passes" A2 channel testing-nonfree
echo 'faked-system-time 20200101T120000!' >"$W/expired/gpg.conf"
sign "$NF/nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst" "$W/expired"
rm "$W/expired/gpg.conf"
check "gpgv itself takes that signature (exit 0, EXPKEYSIG and VALIDSIG)" bash -c "gpg --dearmor <'$W/keys.asc' >'$W/keys.gpg' && gpgv --status-fd 1 --keyring '$W/keys.gpg' '$NF/nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst.sig' '$NF/nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst' 2>/dev/null | grep -q '^\[GNUPG:\] EXPKEYSIG'"
refuse "a package signed by a trusted key that has expired" "nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst has no good signature by $FPR or $EXP" A2 channel testing-nonfree
nonfree_set
mkdb "$NF" simurvan-nonfree
f=$NF/nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst
GNUPGHOME=$W/other gpg --batch --yes --quiet --detach-sign -o "$W/second.sig" -- "$f"
cat "$W/second.sig" >>"$f.sig"
refuse "a package whose .sig holds a second signature beside the good one" "nvidia-580xx-utils-$NVU-x86_64.pkg.tar.zst has no good signature by $FPR" A channel testing-nonfree

nonfree_set
mkdb "$NF" simurvan-nonfree
sign "$NF/simurvan-nonfree.db" "$W/other"
refuse "a database signed by another key" "simurvan-nonfree.db has no good signature by $FPR" A channel testing-nonfree
rm -f "$NF/simurvan-nonfree.db.sig"
refuse "a database without a signature" "simurvan-nonfree.db has no good signature" A channel testing-nonfree
rm -rf -- "$NF"
refuse "no [simurvan-nonfree] published at all" 'no simurvan-nonfree.db at' A channel testing-nonfree
refuse "a -nonfree channel it is not published for" 'not published for stable' A channel stable-nonfree

# ------------------------------------------------------------- testing
T=$W/srv/testing
free_set() {
    rm -rf -- "$T"
    mkdir -p "$T"
    mkpkg "$T" simurvan-keyring "$(rv simurvan-keyring)" any GPL-3.0-only pacman
    mkpkg "$T" simurvan-snapshot "$(rv simurvan-snapshot)" any GPL-3.0-only pacman
    mkpkg "$T" quickshell "$(rv quickshell)" x86_64 LGPL-3.0-only qt6-base
    mkpkg "$T" hyprland "$(rv hyprland)" x86_64 BSD-3-Clause mesa
    local k
    for k in linux-t2 linux-surface; do
        mkpkg "$T" "$k" "$(rv "$k")" x86_64 GPL-2.0-only kmod
        mkpkg "$T" "$k-headers" "$(rv "$k")" x86_64 GPL-2.0-only pahole
    done
    mkpkg "$T" simurvan "0.0.1.r1.g$(git -C "$ROOT" rev-parse --short=8 HEAD 2>/dev/null || echo 0)-1" x86_64 GPL-3.0-only pacman
}
free_set
mkdb "$T" simurvan
check "[simurvan] whole, signed, each recipe at its version: passes" A channel testing
free_set
mkpkg "$T" nvidia-580xx "$NV" x86_64 LicenseRef-NVIDIA "linux=$LINUX"
mkdb "$T" simurvan
refuse "a nonfree package in [simurvan]" "nvidia-580xx is NONFREE_PACKAGES', never \[simurvan\]'s" A channel testing
free_set
mkpkg "$T" something 1-1 x86_64 LicenseRef-Foo ""
mkdb "$T" simurvan
refuse "a LicenseRef-* license in [simurvan]" 'something has a LicenseRef-\* license' A channel testing
free_set
rm -f "$T"/hyprland-*
mkpkg "$T" hyprland 0.0.1-1 x86_64 BSD-3-Clause mesa
mkdb "$T" simurvan
refuse "a recipe's package at another version" "hyprland is 0.0.1-1, but its recipe builds $(rv hyprland)" A channel testing
free_set
rm -f "$T"/quickshell-*
mkdb "$T" simurvan
refuse "a recipe's package missing" 'quickshell is not published' A channel testing
free_set
rm -f "$T"/linux-surface-headers-*
mkdb "$T" simurvan
refuse "a hardware kernel without its headers (ADR 0068)" "linux-surface-headers is not published \\(its recipe builds $(rv linux-surface)\\)" A channel testing
free_set
rm -f "$T"/linux-t2-[0-9]*
mkpkg "$T" linux-t2 7.3.5.arch1-1 x86_64 GPL-2.0-only kmod
mkdb "$T" simurvan
refuse "a hardware kernel at another version (ADR 0068)" "linux-t2 is 7.3.5.arch1-1, but its recipe builds $(rv linux-t2)" A channel testing
if git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null | grep -qx false; then
    free_set
    rm -f "$T"/simurvan-0.0.1*
    mkpkg "$T" simurvan 0.0.1.r1.gdeadbeef-1 x86_64 GPL-3.0-only pacman
    mkdb "$T" simurvan
    refuse "simurvan from a commit not in this history" 'names no commit of this history \(deadbeef\)' A channel testing
fi
refuse "an unknown channel" 'unknown channel' A channel nightly

# --------------------------------------------------------------- table
# pacman: data in $FAKE/repo (NAME VERSION REPO DEPENDS MODULE-RELEASE),
# any other name is an extra package with no dependency; FAKE_MISSING
# names one pacman cannot find.
cat >"$W/repo.tsv" <<S
nvidia-open 620.73.04-2 extra linux $REL
nvidia-utils 620.73.04-1 extra - -
nvidia-580xx $NV simurvan-nonfree linux=$LINUX $REL
nvidia-580xx-utils $NVU simurvan-nonfree - -
S
cat >"$W/bin/pacman" <<'S'
#!/usr/bin/env bash
op='' fmt='' cache='' conf='' dd='' pkgs=()
while (($#)); do
    case $1 in
        --dbpath) shift 2; continue ;;
        --config) conf=$2; shift 2; continue ;;
        --print-format) fmt=$2; shift 2; continue ;;
        --cachedir) cache=$2; shift 2; continue ;;
        -Sy | -Sp | -Si | -Sw) op=$1 ;;
        -dd) dd=1 ;;
        --noconfirm | --disable-sandbox | --) ;;
        *) pkgs+=("$1") ;;
    esac
    shift
done
row() { awk -v n="$1" '$1 == n' "$FAKE/repo.tsv"; }
info() { # NAME -> NAME VER REPO DEPS REL
    local r
    r=$(row "$1")
    [[ -n $r ]] && echo "$r" || echo "$1 1-1 extra - -"
}
case $op in
    -Sy) grep -q '^\[simurvan-nonfree\]$' "$conf" && grep -q '^Server = file://' "$conf" || { echo "error: no [simurvan-nonfree] served here" >&2; exit 1; }
         echo sy >>"$FAKE/calls" ;;
    -Sp) for p in "${pkgs[@]}"; do
             [[ $p == "${FAKE_MISSING:-none}" ]] && { echo "error: target not found: $p" >&2; exit 1; }
         done
         for p in "${pkgs[@]}"; do
             read -r n v r d _ < <(info "$p")
             case $fmt in
                 # the real -Sp lists the dependencies too, theirs first
                 %r) [[ $d != - ]] && echo extra; echo "$r" ;;
                 *) echo "$n $v $n-$v-x86_64.pkg.tar.zst" ;;
             esac
         done ;;
    -Si) read -r n v r d _ < <(info "${pkgs[0]}")
         printf 'Repository      : %s\nName            : %s\nDepends On      : %s\n' "$r" "$n" "$([[ $d == - ]] && echo None || echo "$d")" ;;
    -Sw) # without -dd the real -Sw fetches the whole dependency closure (165 packages for nvidia-open): the runner's disk
         [[ -n $dd ]] || { echo "error: failed to commit transaction (unexpected error)" >&2; exit 1; }
         read -r n v r d rel < <(info "${pkgs[0]}")
         t=$(mktemp -d)
         printf 'pkgname = %s\n' "$n" >"$t/.PKGINFO"
         [[ $rel != - ]] && install -D -m644 /dev/null "$t/usr/lib/modules/${FAKE_REL:-$rel}/extramodules/nvidia.ko.zst"
         (cd "$t" && tar --zstd -cf "$cache/$n-$v-x86_64.pkg.tar.zst" .)
         rm -rf "$t" ;;
esac
S
# shellcheck disable=SC2016  # $* and $FAKE are the fake pacman-key's, expanded when it runs
printf '#!/bin/sh\necho "$*" >>"$FAKE/keycalls"\nexit 0\n' >"$W/bin/pacman-key"
chmod +x "$W/bin/pacman" "$W/bin/pacman-key"
printf '[options]\nArchitecture = x86_64\n\n[core]\nServer = file:///none\n' >"$W/pacman.conf"
TA() { FAKE="$W" AUDIT_GPGDIR="$W/nogpg" AUDIT_PACMAN_CONF="$W/pacman.conf" SIMURVAN_MACHINE=x86_64 A table testing; }
rows=$(python3 - "$ROOT/system/usr/share/simurvan/config/hardware.toml" <<'PY'
import sys, tomllib
t = tomllib.load(open(sys.argv[1], "rb"))
n = 0
for r in t["row"]:
    w = r.get("when", [])
    if w and not any("x86_64" in x.get("arch", ["x86_64"]) for x in w):
        continue
    n += bool(r.get("packages") or r.get("nonfree"))
print(n)
PY
)
TA >"$W/out" 2>&1
check "table: every x86_64 row that installs anything resolves" bash -c "grep -q 'every check passed' '$W/out' && [[ \$(grep -cE '^ok    row [a-z0-9-]+: .* resolve, ' '$W/out') == $rows ]] && ((${rows:-0} > 10))"
check "table: the Turing-and-newer path, nvidia-open's modules for the snapshot's kernel" grep -q "row nvidia-turing-and-newer: nvidia-open 620.73.04-2 carries its modules for $REL" "$W/out"
check "table: the Maxwell, Pascal, Volta path, from [simurvan-nonfree], its modules for the snapshot's kernel" bash -c "grep -q 'row nvidia-maxwell-pascal-volta: nvidia-580xx comes from \[simurvan-nonfree\]' '$W/out' && grep -q 'row nvidia-maxwell-pascal-volta: nvidia-580xx-utils comes from \[simurvan-nonfree\]' '$W/out' && grep -q 'row nvidia-maxwell-pascal-volta: nvidia-580xx $NV carries its modules for $REL' '$W/out'"
check "table: the nouveau path installs nothing (the kernel's own driver)" fails grep -q 'row nvidia-nouveau' "$W/out"
check "table: a fresh machine's keyring is made before the key is added and trusted" bash -c "[[ \$(sed 's/ .*//' '$W/keycalls' | head -3 | tr '\n' ' ') == '--init --add --lsign-key ' ]]"
check "table: [simurvan-nonfree] synced through the installer's own section" grep -qx sy "$W/calls"
refuse "table: a row pacman cannot resolve" 'row nvidia-turing-and-newer: pacman cannot resolve .*target not found: nvidia-open' env FAKE_MISSING=nvidia-open bash -c "$(declare -f A TA); W='$W' AUDIT='$AUDIT' FPR='$FPR' LINUX='$LINUX'; TA"
refuse "table: modules for another kernel" 'nvidia-open 620.73.04-2 has modules for another kernel than 7.3.6-arch1-1' env FAKE_REL=7.3.5-arch1-1 bash -c "$(declare -f A TA); W='$W' AUDIT='$AUDIT' FPR='$FPR' LINUX='$LINUX'; TA"
sed -i 's/^nvidia-580xx-utils .*/nvidia-580xx-utils 1-1 extra - -/' "$W/repo.tsv"
refuse "table: a nonfree package from another repository" 'nvidia-580xx-utils does not come from \[simurvan-nonfree\]' TA

# ------------------------------------------------------------- wiring
check "Packages audits both channels and the table after every publisher (the hardware kernels too, ADR 0068)" python3 - "$ROOT/.github/workflows/packages.yml" <<'PY'
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
j = w["jobs"]["audit"]
assert set(j["needs"]) == {"publish", "nonfree", "hardware-kernels-publish"}, j["needs"]
assert "!cancelled()" in j["if"], j["if"]
runs = "\n".join(s.get("run", "") for s in j["steps"])
for c in ("channel testing", "channel testing-nonfree", "table testing", "use-snapshot.sh"):
    assert c in runs, c
assert any("fetch-history.sh" in s.get("run", "") for s in j["steps"])  # the commit's whole history, not every branch
PY

# ----------------------------------------------------------- workflows
# A step's shell text holds no ${{ }}: GitHub pastes the value into the
# script before bash reads it, so a dispatch input (a day, soak days), a
# step's output or a matrix value would run as code. Values reach the
# shell as env: variables, quoted there (audit SH-14).
check "no workflow pastes an expression into a step's shell text (audit SH-14)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import re, sys, yaml
bad = []
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    for jn, j in (w.get("jobs") or {}).items():
        for i, s in enumerate(j.get("steps") or []):
            for m in re.finditer(r"\$\{\{.*?\}\}", s.get("run") or ""):
                bad.append(f"{f.rsplit('/', 1)[1]} job {jn} step {i + 1} ({s.get('name', 'unnamed')}): {m.group(0)}")
assert not bad, "\n".join(bad)
PY

# A concurrency group shared by several writers (Packages' publish and
# hardware-kernels-publish, Promote: one writer to the package repository
# at a time) queues them: with GitHub's default (queue: single) a newer
# member cancels the one waiting, so the daily Promote run could cancel a
# waiting publish of a main commit without a word (audit SH-15). Only
# where nothing is cancelled in progress: queue: max and
# cancel-in-progress: true is a validation error.
check "writers sharing a concurrency group queue instead of cancelling each other (audit SH-15)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import collections, sys, yaml
groups = collections.defaultdict(list)
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    name = f.rsplit("/", 1)[1]
    blocks = [(name, w.get("concurrency"))]
    blocks += [(f"{name} job {jn}", j.get("concurrency")) for jn, j in (w.get("jobs") or {}).items()]
    for where, c in blocks:
        if c is None:
            continue
        if isinstance(c, str):
            c = {"group": c}
        if c.get("cancel-in-progress") is True:
            continue
        groups[str(c["group"]).lower()].append((where, c.get("queue", "single")))
bad = [f"{w}: group {g} queue {q}" for g, ms in groups.items() if len(ms) > 1 for w, q in ms if q != "max"]
assert not bad, "\n".join(bad)
# Packages' publish, hardware-kernels-publish and pkgs-publish (ADR 0388),
# Promote, Key transition's sign (ADR 0145), and Packages (aarch64)'s
# publish (RX-CI-9).
assert len(groups["packages-publish"]) == 6, groups["packages-publish"]
PY

# One version of each action across the workflows: two majors of
# upload-artifact or download-artifact behave differently (merging,
# digests) and the older ran on a retired runtime (audit RX-CI-18).
check "every action is pinned to one commit in every workflow (audit RX-CI-18)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import collections, sys, yaml
pins = collections.defaultdict(set)
for f in sys.argv[1:]:
    for j in (yaml.safe_load(open(f)).get("jobs") or {}).values():
        for st in j.get("steps") or []:
            u = str(st.get("uses") or "")
            if "@" in u and not u.startswith("./"):
                a, ref = u.split("@", 1)
                pins[a].add(ref)
bad = [f"{a}: {sorted(r)}" for a, r in pins.items() if len(r) > 1]
assert not bad, "\n".join(bad)
PY

# actionlint is told to ignore the queue: key it does not know yet
# (tests/ci/actionlint.sh), so nothing else would catch a typo or a
# combination GitHub refuses, and a refused workflow file stops running
# with no red check (audit RX-CI-15): queue is max or single, and queue:
# max never goes with a cancel-in-progress that can be true.
check "every concurrency queue: is max or single, and max never cancels in progress (audit RX-CI-15)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import sys, yaml
bad = []
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    name = f.rsplit("/", 1)[1]
    blocks = [(name, w.get("concurrency"))]
    blocks += [(f"{name} job {jn}", j.get("concurrency")) for jn, j in (w.get("jobs") or {}).items()]
    for where, c in blocks:
        if not isinstance(c, dict) or "queue" not in c:
            continue
        q, cip = c["queue"], c.get("cancel-in-progress", False)
        if q not in ("max", "single"):
            bad.append(f"{where}: queue {q!r}")
        elif q == "max" and cip is not False:
            bad.append(f"{where}: queue max with cancel-in-progress {cip!r}")
assert not bad, "\n".join(bad)
PY

# Each Codeberg channel has writers in one concurrency group only: two
# mirror-syncs of one channel at once (Promote's daily mirror and the
# aarch64 publish) could upload an older database over a newer one and
# delete files the other's database names (audit RX-CI-9).
check "every mirror-sync of a channel runs in one concurrency group (audit RX-CI-9)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import collections, re, sys, yaml
chan = re.compile(r"\b(?:testing|stable)(?:-aarch64)?\b")
writers = collections.defaultdict(set)
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    for jn, j in (w.get("jobs") or {}).items():
        c = j.get("concurrency") or w.get("concurrency")
        g = (c if isinstance(c, str) else (c or {}).get("group")) or f"{f} job {jn} (no group)"
        for st in j.get("steps") or []:
            run = st.get("run") or ""
            if "mirror-sync.sh" not in run:
                continue
            for line in run.splitlines():
                if "mirror-sync.sh" in line or re.match(r"\s*for c in ", line):
                    for ch in chan.findall(line):
                        writers[ch].add(str(g))
bad = [f"{ch}: {sorted(gs)}" for ch, gs in writers.items() if len(gs) > 1]
assert writers, "no mirror-sync found"
assert not bad, "\n".join(bad)
PY

# actions/checkout writes the job's GITHUB_TOKEN into .git/config unless
# told not to, and every later step (the E2E harness, build scripts, what
# they download) can read it there and push with it. Only a job that
# pushes with git keeps it (Move snapshot's move, Promote's branch, and
# its release, which pushes through packaging/promote-pr.sh, ADR 0375, 0383); the
# others, in every workflow, fetch this public repository without it
# (audit SH-7).
check "a checkout keeps no token unless its job pushes with git (audit SH-7)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import sys, yaml
bad, kept = [], set()
for f in sys.argv[1:]:
    name = f.rsplit("/", 1)[1]
    w = yaml.safe_load(open(f))
    for jn, j in (w.get("jobs") or {}).items():
        steps = j.get("steps") or []
        # packaging/promote-pr.sh is Promote's git push (ADR 0375).
        pushes = any("git push" in (s.get("run") or "") or "packaging/promote-pr.sh " in (s.get("run") or "") for s in steps)
        for i, s in enumerate(steps):
            if not str(s.get("uses", "")).startswith("actions/checkout@"):
                continue
            persist = (s.get("with") or {}).get("persist-credentials", True)
            if pushes:
                kept.add(f"{name} {jn}")
            elif persist is not False:
                bad.append(f"{name} job {jn} step {i + 1}: persist-credentials {persist}")
assert not bad, "\n".join(bad)
assert kept == {"move-snapshot.yml move", "promote.yml branch", "promote.yml release"}, kept
PY


# A tag can be moved to other code at any time; a commit SHA cannot. Every
# action runs at a full SHA with its release in a comment, the comment
# Dependabot reads to propose the next one (.github/dependabot.yml). One
# SHA is one release everywhere, so a half-done bump cannot leave two
# (audit SH-20).
check "every action runs at a full commit SHA, its release in a comment (audit SH-20), none on Node.js 20 (audit RV-CI-9)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import collections, re, sys
bad, seen = [], collections.defaultdict(set)
for f in sys.argv[1:]:
    name = f.rsplit("/", 1)[1]
    for n, line in enumerate(open(f), 1):
        m = re.match(r"\s*(?:-\s+)?uses:\s*(.*)$", line)
        if not m:
            continue
        p = re.fullmatch(r"([\w.-]+/[\w.-]+)(/[\w./-]+)?@([0-9a-f]{40}) # (v\d+(?:\.\d+){0,2})", m.group(1).strip())
        if not p:
            bad.append(f"{name}:{n}: {m.group(1).strip()}")
            continue
        seen[(p.group(1), p.group(3))].add(p.group(4))
        seen[(p.group(1), p.group(4))].add(p.group(3))
bad += [f"{k[0]} {k[1]} is {sorted(v)}" for k, v in seen.items() if len(v) > 1]
# Releases that run on Node.js 20, which GitHub's runners no longer run
# (they force Node.js 24 on them, warning each time): actions/checkout
# before v5 (audit RV-CI-9).
MIN_MAJOR = {"actions/checkout": 5}
for (action, x), _ in seen.items():
    if action in MIN_MAJOR and x.startswith("v") and int(x[1:].split(".")[0]) < MIN_MAJOR[action]:
        bad.append(f"{action} {x}: a release before v{MIN_MAJOR[action]} runs on Node.js 20")
assert not bad, "\n".join(bad)
assert seen, "no action found"
PY
check "Dependabot proposes the next release of every pinned action (audit SH-20)" python3 - "$ROOT/.github/dependabot.yml" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert d["version"] == 2, d
u = [x for x in d["updates"] if x["package-ecosystem"] == "github-actions"]
assert len(u) == 1 and u[0]["directory"] == "/", u
assert u[0]["schedule"]["interval"] in ("daily", "weekly"), u[0]["schedule"]
PY

# pacman -Sy and then an install is a partial upgrade on a rolling image:
# the new package can need a newer glibc than the image has. A sync that
# installs is -Syu; -Sy that only reads the databases (E2E's pacman -Si
# after it) installs nothing and stays (audit SH-20).
check "no workflow installs a package from a partial sync (pacman -Sy without -u) (audit SH-20)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import re, sys, yaml
bad = []
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    for jn, j in (w.get("jobs") or {}).items():
        for i, s in enumerate(j.get("steps") or []):
            for m in re.finditer(r"pacman\s+-S([a-z]*)((?:[ \t]+[^\s;&|]+)*)", s.get("run") or ""):
                ops, args = m.group(1), m.group(2).split()
                if "y" not in ops or "u" in ops:
                    continue
                if any(not a.startswith("-") for a in args):
                    bad.append(f"{f.rsplit('/', 1)[1]} job {jn} step {i + 1}: {m.group(0).strip()}")
assert not bad, "\n".join(bad)
PY


# archlinux:latest is rebuilt every week: two runs of one commit started
# from different systems. Every job's container runs at an image index
# digest, written with its dated tag (docs/RELEASING.md), and one image is
# one digest in every workflow (audit SH-16).
check "every job's container runs at an image digest, one digest per image (audit SH-16)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import collections, re, sys, yaml
bad, seen = [], collections.defaultdict(set)
for f in sys.argv[1:]:
    w = yaml.safe_load(open(f))
    for jn, j in (w.get("jobs") or {}).items():
        refs = [j.get("container")] + [s for s in (j.get("services") or {}).values()]
        # A container named by the matrix (${{ matrix.image }}) is each
        # row's image; a row with none ('') runs on the runner itself.
        m = re.fullmatch(r"\$\{\{\s*matrix\.(\w+)\s*\}\}", str(refs[0] or ""))
        if m:
            mx = (j.get("strategy") or {}).get("matrix") or {}
            rows = list(mx.get("include") or []) + [{m.group(1): v} for v in mx.get(m.group(1), [])]
            refs = [r.get(m.group(1)) or None for r in rows] + refs[1:]
            if not any(refs):
                bad.append(f"{f.rsplit('/', 1)[1]} job {jn}: no row names an image")
        for c in refs:
            if c is None:
                continue
            ref = c if isinstance(c, str) else c.get("image", "")
            m = re.fullmatch(r"([a-z0-9./_-]+):([\w.-]+)@sha256:([0-9a-f]{64})", ref)
            if not m:
                bad.append(f"{f.rsplit('/', 1)[1]} job {jn}: {ref}")
                continue
            seen[m.group(1)].add(f"{m.group(2)}@{m.group(3)}")
bad += [f"{img} is {sorted(v)}" for img, v in seen.items() if len(v) > 1]
assert not bad, "\n".join(bad)
assert set(seen) == {"archlinux", "debian"}, sorted(seen)
PY


# A write-scoped token where a build runs lets that build (pacman, makepkg
# of upstream sources, cargo, mkarchiso, and what each downloads) push to
# this repository or rewrite its releases. Write is granted per job, to
# exactly the jobs that write, each with why: ISO's publish job on a v*
# tag (it builds nothing), Move snapshot's move and Promote's branch
# and release (their branches, pull requests and the checks they start,
# audit SH-13, ADR 0375, 0383), and the weekly theme catalog check's one
# issue (ADR 0420; it checks out no token and builds nothing).
# Every other job reads at most (audit SH-7).
check "only the jobs that publish hold a write token; ISO's build reads, its publish job writes on a tag (audit SH-7)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import sys, yaml
WRITERS = {
    ("iso.yml", "publish"): {"contents"},
    ("move-snapshot.yml", "move"): {"contents", "pull-requests", "actions"},
    ("promote.yml", "branch"): {"contents", "actions"},
    ("promote.yml", "release"): {"contents", "pull-requests", "actions"},
    ("theme-catalog-contract.yml", "contract"): {"issues"},
}
def scopes(p):
    if p is None:
        return None
    if isinstance(p, str):
        return {"*": p}
    return dict(p)
bad, writes = [], {}
for f in sys.argv[1:]:
    name = f.rsplit("/", 1)[1]
    w = yaml.safe_load(open(f))
    top = scopes(w.get("permissions"))
    if top is None:
        bad.append(f"{name}: no permissions: (the repository default applies)")
    for jn, j in (w.get("jobs") or {}).items():
        p = scopes(j.get("permissions"))
        p = top if p is None else p
        wr = {k for k, v in (p or {}).items() if v in ("write", "write-all")}
        if wr:
            writes[(name, jn)] = wr
bad += [f"{k[0]} job {k[1]} writes {sorted(v)}" for k, v in writes.items() if WRITERS.get(k) != v]
bad += [f"{k[0]} job {k[1]} lacks the write it needs, {sorted(v)}" for k, v in WRITERS.items() if k not in writes]
w = yaml.safe_load(open([f for f in sys.argv[1:] if f.endswith("/iso.yml")][0]))
if w.get("permissions") != {}:
    bad.append(f"iso.yml: workflow permissions {w.get('permissions')!r}, not {{}}")
jobs = w["jobs"]
for b in ("build", "release-build"):
    if jobs[b].get("permissions") != {"contents": "read"}:
        bad.append(f"iso.yml {b}: permissions {jobs[b].get('permissions')!r}")
    if any("release-iso.sh publish" in (s.get("run") or "") for s in jobs[b]["steps"]):
        bad.append(f"iso.yml {b}: still publishes")
# The ISO's signature is made by a job that only reads (ADR 0144).
for j in ("sign", "archive"):  # archive.org's upload too (ADR 0174)
    if jobs[j].get("permissions") != {"actions": "read"}:
        bad.append(f"iso.yml {j}: permissions {jobs[j].get('permissions')!r}")
pub = jobs.get("publish")
if pub is None:
    bad.append("iso.yml: no publish job")
else:
    if pub.get("needs") != "archive" or pub.get("if") != "startsWith(github.ref, 'refs/tags/v')":
        bad.append(f"iso.yml publish: needs {pub.get('needs')!r}, if {pub.get('if')!r}")
    runs = "\n".join(s.get("run") or "" for s in pub["steps"])
    for word in ("build.sh", "pacman", "makepkg", "cargo", "SIGNING", "secrets."):
        if word in runs or word in str(pub.get("env", "")) or word in str([s.get("env") for s in pub["steps"]]):
            bad.append(f"iso.yml publish: runs {word}")
    if "release-iso.sh publish" not in runs:
        bad.append("iso.yml publish: does not publish with release-iso.sh")
assert not bad, "\n".join(bad)
PY

printf 'repo audit: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
