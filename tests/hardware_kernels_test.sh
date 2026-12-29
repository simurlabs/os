#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the patterns looked for and in the stand-ins written
# Simurvan's hardware kernels (ADR 0068 decision 4), short of building them
# (a kernel build takes CI's runner an hour or more: the Packages workflow's
# hardware-kernels job does it, from exactly these recipes):
#
# - linux-t2 and linux-surface are each Arch's linux of one release
#   (_arch_linux) with one upstream patch set pinned to one full commit id,
#   never a branch; every source is at a fixed address and checked by its
#   sha256, but for the two signature files, which makepkg checks against
#   validpgpkeys (kernel.org's and Arch's kernel maintainers' keys);
# - each patch-set file is read from the pinned commit; the files are the
#   patch set's own, in order;
# - both build through packaging/hardware-kernels/kernel.sh: a kernel and
#   its headers, a release of their own (-t2, -surface) so their modules
#   never share the stock linux's directory;
# - the pin moves only through packaging/bump-hardware-kernel.sh, which
#   reads the commit itself, refuses a commit for another kernel and a
#   tarball kernel.org does not list, and writes only the pin block (here
#   against a local stand-in for upstream); packaging/move-snapshot.sh, the
#   weekly snapshot move, never touches these recipes;
# - kernel.sh reads a config fragment's options the way it checks them
#   after `make olddefconfig`;
# - plan.sh says which kernels a channel lacks (both packages at the
#   recipe's version); verify.sh refuses every way a build can come out
#   wrong (here on stand-in packages); build-packages.sh builds each alone
#   with exactly its signers' keys;
# - the Packages workflow builds them only when their versions are not
#   published, outside the publish lock, checks them, publishes them
#   inside it and mirrors them, and its audit holds them to their recipes;
# - the Hardware kernels workflow builds and checks, on a pull request
#   touching them (or by hand), each kernel the change touches with the
#   same scripts (plan.sh --would-build), and can publish nothing: no
#   secret, no key, no publish or mirror step, and Packages never starts
#   from it.
#
# Needs bash, coreutils, git, awk, sed, tar with zstd, gpg.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 20 <<<"$out")"
    fi
}
fails() { ! "$@"; }

work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-test.XXXXXX)
trap 'rm -rf -- "$work"' EXIT

# A recipe's variables, read the way makepkg reads them (from any directory).
# shellcheck disable=SC2016
var() { (cd / && bash -c 'source "$1/PKGBUILD" >/dev/null; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$1" "$2"); }

KS=$ROOT/packaging/hardware-kernels/kernel.sh
check "kernel.sh parses" bash -n "$KS"
for name in linux-t2 linux-surface; do
    r=$ROOT/packaging/$name
    check "$name: PKGBUILD parses" bash -n "$r/PKGBUILD"
    check "$name: pkgbase is the directory" test "$(var "$r" pkgbase)" = "$name"
    check "$name: its packages are written out in the recipe" grep -qx "pkgname=($name $name-headers)" "$r/PKGBUILD"
    check "$name: a kernel and its headers, nothing else" \
        test "$(var "$r" pkgname | tr '\n' ' ')" = "$name $name-headers "
    arch_linux=$(var "$r" _arch_linux)
    pkgver=$(var "$r" pkgver)
    check "$name: built on one of Arch's linux releases" grep -Eqx '[0-9]+\.[0-9]+(\.[0-9]+)?\.arch[0-9]+-[0-9]+' <<<"$arch_linux"
    check "$name: its version is that release's" test "$pkgver" = "${arch_linux%-*}"
    commit=$(var "$r" _patchset_commit)
    check "$name: the patch set is pinned to a full commit id" grep -Eqx '[0-9a-f]{40}' <<<"$commit"
    check "$name: the pin says when it was read from upstream" grep -Eqx '20[0-9]{2}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} [+-][0-9]{4}' <<<"$(var "$r" _patchset_checked)"
    mapfile -t src < <(var "$r" source)
    mapfile -t sums < <(var "$r" sha256sums)
    check "$name: one sha256 per source" test "${#src[@]}" = "${#sums[@]}"
    skips=0 bad=()
    for i in "${!src[@]}"; do
        s=${src[$i]} u=${src[$i]#*::} h=${sums[$i]:-}
        if [[ $h == SKIP ]]; then
            skips=$((skips + 1))
            [[ $u == *.tar.sign || $u == *.patch.zst.sig ]] || bad+=("$s is not checked by a sha256")
        elif ! [[ $h =~ ^[0-9a-f]{64}$ ]]; then
            bad+=("$s: $h is not a sha256")
        fi
        [[ $u == https://* ]] || bad+=("$s is not fetched over https")
        [[ $u == git+* || $u == *'#branch='* || $u == *'#tag='* ]] && bad+=("$s follows a branch or tag")
        case $u in
            https://cdn.kernel.org/pub/linux/kernel/v*) ;;
            https://github.com/archlinux/linux/releases/download/v"${pkgver%.*}"-"${pkgver##*.}"/*) ;;
            "https://gitlab.archlinux.org/archlinux/packaging/packages/linux/-/raw/$arch_linux/config.x86_64") ;;
            https://raw.githubusercontent.com/*/"$commit"/*) ;;
            *) bad+=("$s is not one of the pinned addresses") ;;
        esac
    done
    check "$name: every source is pinned and checked (${bad[*]:-})" test "${#bad[@]}" = 0
    check "$name: only the two signatures are left to PGP" test "$skips" = 2
    check "$name: signatures by kernel.org's and Arch's kernel keys only" test "$(var "$r" validpgpkeys | sort | tr '\n' ' ')" = \
        "647F28654894E3BD457199BE38DBBDC86092693E 83BC8889351B5DEBBB68416EB8AC08600F108CDF ABAF11C65A2970B130ABE3C479BE3E4300411886 "
    mapfile -t paths < <(var "$r" _patch_paths)
    mapfile -t patches < <(var "$r" _patches)
    check "$name: patches applied in the order listed, each a .patch" test "${#paths[@]}" -gt 0 -a "${#paths[@]}" = "${#patches[@]}"
    check "$name: the listed order is the patch set's own (sorted)" test "$(printf '%s\n' "${paths[@]}" | LC_ALL=C sort)" = "$(printf '%s\n' "${paths[@]}")"
    check "$name: a release of its own (${name#linux})" grep -q 'echo "${pkgbase#linux}" >localversion.20-pkgname' "$KS"
    check "$name: no fragment option is let off without a reason" test "$(var "$r" _unenforced | grep -v '^$' | grep -cv ': .')" = 0
    check "$name: the weekly snapshot move never touches it" fails grep -q "$name" "$ROOT/packaging/move-snapshot.sh"
done
check "linux-t2: t2linux's patch set" test "$(var "$ROOT/packaging/linux-t2" _patchset_url)" = https://github.com/t2linux/linux-t2-patches
check "linux-surface: linux-surface's patch set" test "$(var "$ROOT/packaging/linux-surface" _patchset_url)" = https://github.com/linux-surface/linux-surface
check "linux-t2: the T2's BCE drivers are in its patch set" bash -c "$(declare -f var); var '$ROOT/packaging/linux-t2' _patch_paths | grep -qx '1001-Add-t2bce-driver-stack.patch'"
check "linux-surface: its fragment is the series' config" bash -c "$(declare -f var); s=\$(var '$ROOT/packaging/linux-surface' pkgver | cut -d. -f1-2); test \"\$(var '$ROOT/packaging/linux-surface' _fragment_path)\" = configs/surface-\$s.config"

# kernel.sh's reading of a fragment, as its check after olddefconfig uses it.
cat >"$work/frag" <<'EOF'
# a comment
CONFIG_T2BCE_VHCI=m
CONFIG_HID_APPLE=y
# CONFIG_DEBUG_FOO is not set
CONFIG_STR="a b"
EOF
# shellcheck disable=SC2016
frag=$(bash -c 'source "$1" 2>/dev/null; _hk_fragment_options "$2"' _ "$ROOT/packaging/linux-t2/PKGBUILD" "$work/frag")
check "a fragment's options as kernel.sh checks them" test "$frag" = $'CONFIG_T2BCE_VHCI=m\nCONFIG_HID_APPLE=y\nCONFIG_DEBUG_FOO=n\nCONFIG_STR="a b"'
printf 'CONFIG_T2BCE_VHCI=m\n# CONFIG_HID_APPLE is not set\n' >"$work/.config"
# shellcheck disable=SC2016
vals=$(cd "$work" && bash -c 'source "$1" 2>/dev/null; for k in CONFIG_T2BCE_VHCI CONFIG_HID_APPLE CONFIG_NEVER; do printf "%s " "$(_hk_config_value "$k")"; done' _ "$ROOT/packaging/linux-t2/PKGBUILD")
check "an option the config dropped reads as n" test "$vals" = "m n n "

# The bump, against a stand-in for upstream and for the downloads.
BUMP=$ROOT/packaging/bump-hardware-kernel.sh
mkdir -p "$work/tree/packaging/linux-t2" "$work/tree/packaging/hardware-kernels"
cp "$ROOT/packaging/linux-t2/PKGBUILD" "$work/tree/packaging/linux-t2/"
cp "$KS" "$work/tree/packaging/hardware-kernels/"
cp "$BUMP" "$work/tree/packaging/"
up=$work/upstream
git init -q "$up"
git -C "$up" config uploadpack.allowAnySHA1InWant true
mk_commit() { # mk_commit KVER: a patch set commit for that kernel
    printf 'KVER=%s\n' "$1" >"$up/version"
    printf 'patch one %s\n' "$1" >"$up/1001-a.patch"
    printf 'patch two\n' >"$up/2001-b.patch"
    printf 'CONFIG_T2BCE_VHCI=m\n' >"$up/extra_config"
    printf 'not a patch\n' >"$up/README.md"
    git -C "$up" add -A
    git -C "$up" -c user.name=t -c user.email=t@t commit -qm "for $1"
    git -C "$up" rev-parse HEAD
}
good=$(mk_commit 7.3.6)
other=$(mk_commit 7.4.1)
# Downloads: kernel.org's list names the tarball's real sum unless told not to.
cat >"$work/fetch" <<'EOF'
#!/usr/bin/env bash
case $1 in
    */sha256sums.asc)
        [[ -n ${HK_TEST_UNLISTED:-} ]] && { : >"$2"; exit 0; }
        printf '%s  linux-7.3.6.tar.xz\n' "${HK_TEST_LISTED:-$(printf tarball | sha256sum | cut -d' ' -f1)}" >"$2"
        printf '%s  linux-7.3.7.tar.xz\n' "$(printf 'tarball 7.3.7' | sha256sum | cut -d' ' -f1)" >>"$2" ;;
    */linux-7.3.6.tar.xz) printf tarball >"$2" ;;
    */linux-7.3.7.tar.xz) printf 'tarball 7.3.7' >"$2" ;;
    *.patch.zst) printf archpatch >"$2" ;;
    */config.x86_64) printf config >"$2" ;;
    *) echo "unexpected download $1" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/fetch"
bump() { HK_UPSTREAM="$up" HK_FETCH="$work/fetch" HK_NOW='2026-12-07 12:00 +0330' bash "$work/tree/packaging/bump-hardware-kernel.sh" "$@"; }
P=$work/tree/packaging/linux-t2/PKGBUILD
before=$(cat "$P")
check "a branch name is refused" fails bump linux-t2 main
check "a short commit id is refused" fails bump linux-t2 "${good:0:12}"
check "another recipe is refused" fails bump linux-zen "$good"
out=$(bump linux-t2 "$other" 2>&1) && rc=0 || rc=$?
check "a commit for another kernel is refused, saying so" test "$rc" != 0 -a -n "$(grep -F 'says KVER=7.4.1, not 7.3.6' <<<"$out")"
check "a commit for another kernel changes nothing" test "$(cat "$P")" = "$before"
out=$(HK_TEST_LISTED=$(printf x | sha256sum | cut -d' ' -f1) bump linux-t2 "$good" 2>&1) && rc=0 || rc=$?
check "a tarball kernel.org does not list is refused, saying so" test "$rc" != 0 -a -n "$(grep -F 'kernel.org lists' <<<"$out")"
check "a refused bump changes nothing" test "$(cat "$P")" = "$before"
check "the bump to a good commit works" bump linux-t2 "$good"
# shellcheck disable=SC2016
pinned() { (cd / && bash -c 'source "$1" >/dev/null; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$P" "$1"); }
check "it pins the commit" test "$(pinned _patchset_commit)" = "$good"
check "it takes every top-level patch, in order, and nothing else" test "$(pinned _patch_paths | tr '\n' ' ')" = "1001-a.patch 2001-b.patch "
check "each patch's sum is its content's" test "$(pinned _patch_sums | head -n1)" = "$(printf 'patch one 7.3.6\n' | sha256sum | cut -d' ' -f1)"
check "the fragment and its sum" test "$(pinned _fragment_path) $(pinned _fragment_sum)" = "extra_config $(printf 'CONFIG_T2BCE_VHCI=m\n' | sha256sum | cut -d' ' -f1)"
check "the base's sums by download" test "$(pinned _base_sums | tr '\n' ' ')" = \
    "$(printf tarball | sha256sum | cut -d' ' -f1) SKIP $(printf archpatch | sha256sum | cut -d' ' -f1) SKIP $(printf config | sha256sum | cut -d' ' -f1) "
check "the pin says when it was read" test "$(pinned _patchset_checked)" = '2026-12-07 12:00 +0330'
check "only the patch set moved: pkgrel goes up by one" test "$(pinned pkgrel)" = "$(($(var "$ROOT/packaging/linux-t2" pkgrel) + 1))"
strip_pin() { sed '/^# BEGIN pin/,/^# END pin/d; /^pkgrel=/d' "$1"; }
check "nothing outside the pin block changed" test "$(strip_pin "$P")" = "$(strip_pin "$ROOT/packaging/linux-t2/PKGBUILD")"
check "the bumped recipe still parses and sources" bash -c "cd / && source '$P' >/dev/null && test \${#source[@]} = \${#sha256sums[@]}"
out=$(HK_TEST_UNLISTED=1 bump linux-t2 "$good" 2>&1) && rc=0 || rc=$?
check "a tarball kernel.org's list does not name is refused, saying so" test "$rc" != 0 -a -n "$(grep -F 'does not list linux-7.3.6.tar.xz' <<<"$out")"
rel_now=$(pinned pkgrel)
check "the same commit again moves nothing" bump linux-t2 "$good"
check "and pkgrel stays" test "$(pinned pkgrel)" = "$rel_now"
next=$(mk_commit 7.3.7)
check "a new base for a commit of another kernel is refused" fails bump linux-t2 "$good" --arch-linux 7.3.7.arch1-1
check "--arch-linux takes Arch's pkgver-pkgrel only" fails bump linux-t2 "$next" --arch-linux 7.3.7
check "the bump onto Arch's next linux works" bump linux-t2 "$next" --arch-linux 7.3.7.arch1-1
check "it moves the base, the version, and pkgrel back to 1" test "$(pinned _arch_linux) $(pinned pkgver) $(pinned pkgrel)" = "7.3.7.arch1-1 7.3.7.arch1 1"
check "the new tarball's sum is kernel.org's" test "$(pinned _base_sums | head -n1)" = "$(printf 'tarball 7.3.7' | sha256sum | cut -d' ' -f1)"
cp "$P" "$work/t2-before"
printf 'patch with reserved URL character\n' >"$up/3001-unsafe#name.patch"
bad_path=$(mk_commit 7.3.7)
out=$(bump linux-t2 "$bad_path" 2>&1) && rc=0 || rc=$?
check "linux-t2: a patch path with a reserved URL character is refused" test "$rc" != 0 -a -n "$(grep -F 'unsupported patch path' <<<"$out")"
check "linux-t2: an unsupported patch path leaves the recipe unchanged" cmp "$P" "$work/t2-before"

# linux-surface: the series' patches (patches/<series>/) and config, for
# the kernel patches/<series>/BASE names.
mkdir -p "$work/tree/packaging/linux-surface"
cp "$ROOT/packaging/linux-surface/PKGBUILD" "$work/tree/packaging/linux-surface/"
sup=$work/surface-upstream
git init -q "$sup"
git -C "$sup" config uploadpack.allowAnySHA1InWant true
mk_surface() { # mk_surface BASE [noconfig]: a linux-surface commit whose patches/7.3/BASE says BASE
    rm -rf -- "${sup:?}/patches" "${sup:?}/configs"
    mkdir -p "$sup/patches/7.3" "$sup/patches/7.2" "$sup/configs"
    printf '%s\n' "$1" >"$sup/patches/7.3/BASE"
    printf 'surface one\n' >"$sup/patches/7.3/0001-secureboot.patch"
    printf 'surface two\n' >"$sup/patches/7.3/0002-surface3.patch"
    printf 'old series\n' >"$sup/patches/7.2/0001-old.patch"
    [[ ${2:-} == noconfig ]] || printf 'CONFIG_SURFACE_HID=m\n' >"$sup/configs/surface-7.3.config"
    git -C "$sup" add -A
    git -C "$sup" -c user.name=t -c user.email=t@t commit -qm "BASE $1"
    git -C "$sup" rev-parse HEAD
}
sbump() { HK_UPSTREAM="$sup" HK_FETCH="$work/fetch" HK_NOW='2026-12-07 12:00 +0330' bash "$work/tree/packaging/bump-hardware-kernel.sh" "$@"; }
SP=$work/tree/packaging/linux-surface/PKGBUILD
# shellcheck disable=SC2016
spinned() { (cd / && bash -c 'source "$1" >/dev/null; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$SP" "$1"); }
sbefore=$(cat "$SP")
out=$(sbump linux-surface "$(mk_surface v7.3.5)" 2>&1) && rc=0 || rc=$?
check "linux-surface: a series for another kernel is refused, saying so" test "$rc" != 0 -a -n "$(grep -F "BASE at" <<<"$out" | grep -F 'says v7.3.5, not v7.3.6')"
out=$(sbump linux-surface "$(mk_surface v7.3.6 noconfig)" 2>&1) && rc=0 || rc=$?
check "linux-surface: a commit without the series' config is refused" test "$rc" != 0 -a -n "$(grep -F 'configs/surface-7.3.config is not at' <<<"$out")"
check "linux-surface: a refused bump changes nothing" test "$(cat "$SP")" = "$sbefore"
sgood=$(mk_surface v7.3.6)
check "linux-surface: the bump to a good commit works" sbump linux-surface "$sgood"
check "linux-surface: it takes the series' patches, in order, and no other series'" test "$(spinned _patch_paths | tr '\n' ' ')" = "patches/7.3/0001-secureboot.patch patches/7.3/0002-surface3.patch "
check "linux-surface: and the series' config" test "$(spinned _fragment_path) $(spinned _fragment_sum)" = "configs/surface-7.3.config $(printf 'CONFIG_SURFACE_HID=m\n' | sha256sum | cut -d' ' -f1)"
check "linux-surface: the bumped recipe still parses, one sum per source" bash -c "cd / && source '$SP' >/dev/null && test \${#source[@]} = \${#sha256sums[@]}"
cp "$SP" "$work/surface-before"
surface_path=$'patches/7.3/0003-line\nbreak.patch'
printf 'patch with newline in its name\n' >"$sup/$surface_path"
git -C "$sup" add -- "$surface_path"
git -C "$sup" -c user.name=t -c user.email=t@t commit -qm 'patch with unsupported path'
out=$(sbump linux-surface "$(git -C "$sup" rev-parse HEAD)" 2>&1) && rc=0 || rc=$?
check "linux-surface: a patch path with a newline is refused" test "$rc" != 0 -a -n "$(grep -F 'unsupported patch path' <<<"$out")"
check "linux-surface: an unsupported patch path leaves the recipe unchanged" cmp "$SP" "$work/surface-before"

# plan.sh: which kernels a channel lacks, against stand-in databases.
PLAN=$ROOT/packaging/hardware-kernels/plan.sh
mkdb() { # mkdb DB FILE...: a pacman database naming these package files
    local d=$work/dbsrc i=0 f
    rm -rf -- "$d"
    mkdir -p "$d"
    for f in "${@:2}"; do
        i=$((i + 1))
        mkdir -p "$d/p$i-1"
        printf '%%FILENAME%%\n%s\n\n' "$f" >"$d/p$i-1/desc"
    done
    tar -czf "$1" -C "$d" .
}
t2v=$(var "$ROOT/packaging/linux-t2" pkgver)-$(var "$ROOT/packaging/linux-t2" pkgrel)
sfv=$(var "$ROOT/packaging/linux-surface" pkgver)-$(var "$ROOT/packaging/linux-surface" pkgrel)
plan() { TMPDIR=$work bash "$PLAN" testing "$1" 2>/dev/null; }
mkdb "$work/none.db" "simurvan-1-1-x86_64.pkg.tar.zst"
check "nothing published: both built" test "$(plan "$work/none.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
mkdb "$work/t2.db" "linux-t2-$t2v-x86_64.pkg.tar.zst" "linux-t2-headers-$t2v-x86_64.pkg.tar.zst"
check "one published with its headers: only the other" test "$(plan "$work/t2.db")" = $'build=linux-surface\nmatrix=["linux-surface"]'
mkdb "$work/half.db" "linux-t2-$t2v-x86_64.pkg.tar.zst" "linux-surface-$sfv-x86_64.pkg.tar.zst" "linux-surface-headers-$sfv-x86_64.pkg.tar.zst"
check "a kernel without its headers is built again" test "$(plan "$work/half.db")" = $'build=linux-t2\nmatrix=["linux-t2"]'
mkdb "$work/old.db" "linux-t2-7.0.1.arch1-1-x86_64.pkg.tar.zst" "linux-t2-headers-7.0.1.arch1-1-x86_64.pkg.tar.zst" \
    "linux-surface-$sfv-x86_64.pkg.tar.zst" "linux-surface-headers-$sfv-x86_64.pkg.tar.zst"
check "another version published: built at the recipe's" test "$(plan "$work/old.db")" = $'build=linux-t2\nmatrix=["linux-t2"]'
mkdb "$work/all.db" "linux-t2-$t2v-x86_64.pkg.tar.zst" "linux-t2-headers-$t2v-x86_64.pkg.tar.zst" \
    "linux-surface-$sfv-x86_64.pkg.tar.zst" "linux-surface-headers-$sfv-x86_64.pkg.tar.zst"
check "both published: nothing built" test "$(plan "$work/all.db")" = $'build=\nmatrix=[]'
printf 'not a database' >"$work/bad.db"
check "a database that cannot be read: everything built" test "$(plan "$work/bad.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
# Downloaded (no DB argument), through a stand-in curl: a channel with no
# database yet (404) builds everything; any other failure plans nothing and
# fails, rather than starting both kernels for a network error (RX-CI-6).
mkdir -p "$work/curl"
cat >"$work/curl/curl" <<'C'
#!/usr/bin/env bash
out='' code=${FAKE_CODE:?}
while (($#)); do case $1 in -o) out=$2; shift 2 ;; -w) shift 2 ;; *) shift ;; esac; done
[[ $code == 200 ]] && cp -- "$FAKE_DB" "$out"
[[ $code == 000 ]] && { echo "curl: (7) Failed to connect" >&2; exit 7; }
printf '%s' "$code"
C
chmod +x "$work/curl/curl"
dplan() { PATH="$work/curl:$PATH" FAKE_DB=$work/all.db FAKE_CODE=$1 TMPDIR=$work bash "$PLAN" testing 2>/dev/null; }
check "a downloaded database is planned on" test "$(dplan 200)" = $'build=\nmatrix=[]'
check "a channel with no database yet: everything built" test "$(dplan 404)" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
check "a database GitHub fails to serve stops the plan" fails dplan 503
check "a download that cannot connect stops the plan" fails dplan 000
# --would-build: the build-only workflow's plan, publication or not.
wplan() { TMPDIR=$work bash "$PLAN" --would-build "$@" 2>/dev/null; }
check "would-build: both built though testing has both" test "$(wplan testing "$work/all.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
out=$(TMPDIR=$work bash "$PLAN" --would-build testing "$work/t2.db" 2>&1 >/dev/null)
check "would-build: says what the publish would do with each" test -n "$(grep -F 'linux-t2' <<<"$out" | grep -F 'would not rebuild it')" -a -n "$(grep -F 'linux-surface' <<<"$out" | grep -F 'the publish would build it')"
check "would-build: says nothing is published" grep -qF 'nothing published' <<<"$out"
printf 'packaging/linux-t2/PKGBUILD\n' >"$work/ch-t2"
check "would-build: a change to linux-t2's recipe builds only linux-t2" test "$(wplan --changed "$work/ch-t2" testing "$work/all.db")" = $'build=linux-t2\nmatrix=["linux-t2"]'
printf 'packaging/linux-surface/PKGBUILD\ndocs/x.md\n' >"$work/ch-sf"
check "would-build: a shared path with a recipe's builds both" test "$(wplan --changed "$work/ch-sf" testing "$work/all.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
printf 'packaging/hardware-kernels/verify.sh\n' >"$work/ch-v"
check "would-build: a change to verify.sh builds both" test "$(wplan --changed "$work/ch-v" testing "$work/all.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
: >"$work/ch-none"
check "would-build: no change named builds both" test "$(wplan --changed "$work/ch-none" testing "$work/all.db")" = $'build=linux-t2 linux-surface\nmatrix=["linux-t2","linux-surface"]'
check "--changed without --would-build is refused" fails bash "$PLAN" --changed "$work/ch-t2" testing "$work/all.db"
check "plan.sh refuses an unknown option" fails bash "$PLAN" --publish testing "$work/all.db"

# verify.sh: what a build must have made, on stand-in packages. make and
# modinfo are stand-ins too (the module build itself needs the real
# headers: CI's build job runs it on the real packages).
VERIFY=$ROOT/packaging/hardware-kernels/verify.sh
mkdir -p "$work/bin"
printf '%s\n' '#!/usr/bin/env bash' \
    '# make -C BUILD M=DIR modules: the module, unless told it does not build.' \
    '[[ -z ${HK_MAKE_FAILS:-} ]] || { echo "error: headers broken" >&2; exit 2; }' \
    'for a; do [[ $a == M=* ]] && : >"${a#M=}/simurvan_probe.ko"; done' \
    'exit 0' >"$work/bin/make"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s SMP preempt mod_unload\n" "$HK_VERMAGIC"' >"$work/bin/modinfo"
chmod +x "$work/bin/make" "$work/bin/modinfo"
# The keyboard modules verify.sh holds RECIPE to.
modules_of() { sed -n "s/^    $1) MODULES=(\(.*\)) ;;\$/\1/p" "$VERIFY"; }
# mkkernel RECIPE VERSION RELEASE [options]: the recipe's two packages, as
# makepkg makes them, under $work/pk.
#   nosig        the boot image without the x86 boot signature
#   pkgbase=X    pkgbase says X
#   drop=M       no module file for M
#   builtin=M    M built in (modules.builtin) instead of a file
mkkernel() {
    local recipe=$1 ver=$2 rel=$3 opt r=$work/pk/root m sig=HdrS pkgbase=$1 drop=' ' builtin=' '
    shift 3
    for opt; do
        case $opt in
            nosig) sig=XXXX ;;
            pkgbase=*) pkgbase=${opt#pkgbase=} ;;
            drop=*) drop+="${opt#drop=} " ;;
            builtin=*) builtin+="${opt#builtin=} " ;;
        esac
    done
    rm -rf -- "$work/pk"
    mkdir -p "$r/usr/lib/modules/$rel/kernel/drivers" "$r/usr/lib/modules/$rel/build"
    { head -c $((0x202)) /dev/zero; printf '%s' "$sig"; head -c 64 /dev/zero; } >"$r/usr/lib/modules/$rel/vmlinuz"
    printf '%s\n' "$pkgbase" >"$r/usr/lib/modules/$rel/pkgbase"
    : >"$r/usr/lib/modules/$rel/modules.builtin"
    : >"$r/usr/lib/modules/$rel/build/Makefile"
    for m in $(modules_of "$recipe"); do
        [[ $drop == *" $m "* ]] && continue
        if [[ $builtin == *" $m "* ]]; then
            printf 'kernel/drivers/%s.ko\n' "${m//_/-}" >>"$r/usr/lib/modules/$rel/modules.builtin"
        else
            : >"$r/usr/lib/modules/$rel/kernel/drivers/${m//_/-}.ko.zst"
        fi
    done
    (cd "$r" && tar --zstd -cf "$work/pk/$recipe-$ver-x86_64.pkg.tar.zst" --exclude='./usr/lib/modules/*/build' .)
    (cd "$r" && tar --zstd -cf "$work/pk/$recipe-headers-$ver-x86_64.pkg.tar.zst" "./usr/lib/modules/$rel/build")
}
verify() { # verify RECIPE [FILE...]: verify.sh's words, and its status
    PATH=$work/bin:$PATH TMPDIR=$work HK_VERMAGIC=${HK_VERMAGIC:-$rel} bash "$VERIFY" "$@" 2>&1
}
says() { # says PATTERN CMD...: CMD fails, saying PATTERN
    local pat=$1 out
    shift
    out=$("$@" 2>&1) && { printf 'accepted:\n%s\n' "$out"; return 1; }
    grep -qF -- "$pat" <<<"$out" || { printf 'refused for another reason:\n%s\n' "$out"; return 1; }
}
said() { # said PATTERN CMD...: CMD passes, saying PATTERN
    local pat=$1 out
    shift
    out=$("$@" 2>&1) || { printf 'refused:\n%s\n' "$out"; return 1; }
    grep -qF -- "$pat" <<<"$out" || { printf 'passed without saying it:\n%s\n' "$out"; return 1; }
}
for recipe in linux-t2 linux-surface; do
    pv=$(var "$ROOT/packaging/$recipe" pkgver) pr=$(var "$ROOT/packaging/$recipe" pkgrel)
    v=$pv-$pr
    rel=${pv/.arch/-arch}-$pr${recipe#linux}
    files=("$work/pk/$recipe-$v-x86_64.pkg.tar.zst" "$work/pk/$recipe-headers-$v-x86_64.pkg.tar.zst")
    mods=$(modules_of "$recipe")
    first=${mods%% *}
    check "$recipe: verify.sh holds it to keyboard modules" test -n "$mods"
    mkkernel "$recipe" "$v" "$rel"
    check "$recipe: what a good build makes passes, a module built against its headers" \
        said "a module builds against them (vermagic $rel)" verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "$rel" "builtin=$first"
    check "$recipe: a keyboard module built into the kernel counts" said '(1 built in)' verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "$rel" "drop=$first"
    check "$recipe: a keyboard module neither built nor built in is refused" says "neither built nor built in: $first" verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "$rel" nosig
    check "$recipe: a boot image without the boot signature is refused" says 'no x86 boot signature' verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "$rel" pkgbase=linux
    check "$recipe: a pkgbase that is not the recipe's is refused" says "pkgbase is not $recipe" verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "${rel%"${recipe#linux}"}"
    check "$recipe: a release without its own suffix is refused" says "does not end in ${recipe#linux}" verify "$recipe" "${files[@]}"
    mkkernel "$recipe" "$v" "$rel"
    check "$recipe: the headers package missing is refused" says "$recipe-headers-$v-x86_64.pkg.tar.zst was not built" verify "$recipe" "${files[0]}"
    check "$recipe: a package of another version is refused" says "is not $recipe-$v or $recipe-headers-$v" verify "$recipe" "${files[@]}" "$work/pk/$recipe-0.1-1-x86_64.pkg.tar.zst"
    check "$recipe: headers that build no module are refused" says "a module does not build against $recipe-headers" env HK_MAKE_FAILS=1 PATH="$work/bin:$PATH" TMPDIR="$work" HK_VERMAGIC="$rel" bash "$VERIFY" "$recipe" "${files[@]}"
    check "$recipe: a module built for another kernel is refused" says "not $rel" env HK_VERMAGIC=7.0.0-arch1-1 PATH="$work/bin:$PATH" TMPDIR="$work" bash "$VERIFY" "$recipe" "${files[@]}"
done
check "verify.sh knows only the two recipes" says 'not a hardware kernel recipe: linux-zen' verify linux-zen

# build-packages.sh: each hardware kernel alone, with exactly its signers'
# keys, each file the key its name says.
BP=$ROOT/packaging/build-packages.sh
check "build-packages.sh builds each one alone (--only)" grep -q '|linux-t2|linux-surface)\$' "$BP"
check "it imports the keys into builder's own keyring, which makepkg reads" grep -qF 'env_bin+=(GNUPGHOME="$work/gnupg")' "$BP"
for f in "$ROOT"/packaging/hardware-kernels/keys/*.asc; do
    fpr=$(gpg --batch --show-keys --with-colons -- "$f" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    check "keys/${f##*/} is the key its name says" test "$fpr" = "$(basename -- "$f" .asc)"
done
check "the keys are exactly the recipes' validpgpkeys" test \
    "$(for f in "$ROOT"/packaging/hardware-kernels/keys/*.asc; do basename -- "$f" .asc; done | sort | tr '\n' ' ')" = \
    "$(var "$ROOT/packaging/linux-t2" validpgpkeys | sort | tr '\n' ' ')"

# The Packages workflow: planned, built outside the publish lock (one
# runner each), checked, published inside the lock, mirrored, audited.
WF=$ROOT/.github/workflows/packages.yml
job() { awk -v j="  $1:" '$0 == j { on = 1; print; next } on && /^  [a-z0-9-]+:$/ { exit } on' "$WF"; }
has() { job "$1" | grep -qF -- "$2"; }
check "the plan asks which versions testing lacks" has hardware-kernels-plan 'bash packaging/hardware-kernels/plan.sh testing'
check "the build runs only when there is one to build" has hardware-kernels-build "if: needs.hardware-kernels-plan.outputs.build != ''"
check "one runner per kernel, from the plan" has hardware-kernels-build 'kernel: ${{ fromJSON(needs.hardware-kernels-plan.outputs.matrix) }}'
# hardware-kernels-publish's "What was built", run as the job runs it: no
# kernel is a failed job, not a green one with an annotation (RX-CI-16).
python3 -c '
import sys, yaml
j = yaml.safe_load(open(sys.argv[1]))["jobs"]["hardware-kernels-publish"]
print(next(s["run"] for s in j["steps"] if s.get("name") == "What was built"))' "$ROOT/.github/workflows/packages.yml" >"$work/built.sh"
mkdir -p "$work/built-none/out" "$work/built-one/out" && : >"$work/built-one/out/linux-t2-1-1-x86_64.pkg.tar.zst"
check "hardware-kernels-publish fails when no kernel was built" fails bash -c "cd '$work/built-none' && GITHUB_OUTPUT='$work/built-none/o' sh -e '$work/built.sh'"
check "and goes on with the kernels that were" bash -c "cd '$work/built-one' && GITHUB_OUTPUT='$work/built-one/o' sh -e '$work/built.sh' && grep -qx count=1 '$work/built-one/o'"
check "one build per kernel at a time, never cancelled (RX-CI-6)" python3 -c '
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))["jobs"]["hardware-kernels-build"]["concurrency"]
assert c == {"group": "hardware-kernel-${{ matrix.kernel }}", "cancel-in-progress": False}, c' "$ROOT/.github/workflows/packages.yml"
check "the build makes it through build-packages.sh" has hardware-kernels-build 'build-packages.sh out --only "$KERNEL"'
check "and checks what it made" has hardware-kernels-build 'hardware-kernels/verify.sh "$KERNEL" out/*.pkg.tar.zst'
check "the build holds no publish lock" fails has hardware-kernels-build 'group: packages-publish'
check "the publish takes the publish lock" has hardware-kernels-publish 'group: packages-publish'
check "publishes to testing" has hardware-kernels-publish 'publish-github.sh testing out/*.pkg.tar.zst'
check "and mirrors to Codeberg" has hardware-kernels-publish 'mirror-sync.sh testing'
check "the audit waits for it" has audit 'needs: [publish, nonfree, hardware-kernels-publish]'
check "the audit holds both kernels and their headers to their recipes" grep -q 'linux-t2 linux-t2-headers linux-surface linux-surface-headers' "$ROOT/packaging/repo-audit.sh"

# The build-only workflow: a kernel change built and checked before it
# merges (ADR 0068 decision 4), and nothing it does can publish.
BW=$ROOT/.github/workflows/hardware-kernels.yml
bjob() { awk -v j="  $1:" '$0 == j { on = 1; print; next } on && /^  [a-z0-9-]+:$/ { exit } on' "$BW"; }
bhas() { bjob "$1" | grep -qF -- "$2"; }
triggers() { awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$BW"; }
check "build-only: it exists" test -f "$BW"
check "build-only: on pull requests" grep -qx '  pull_request:' <(triggers)
check "build-only: and by hand on any branch" grep -qx '  workflow_dispatch:' <(triggers)
check "build-only: no other trigger (no push, schedule, workflow_run, pull_request_target)" \
    test "$(triggers | grep -E '^  [a-z_]+:' | tr -d ' \n')" = 'pull_request:workflow_dispatch:'
for p in 'packaging/linux-t2/**' 'packaging/linux-surface/**' 'packaging/hardware-kernels/**' '.github/workflows/hardware-kernels.yml'; do
    check "build-only: a pull request touching $p runs it" grep -qxF "      - $p" <(triggers)
done
check "build-only: only those paths" test "$(triggers | grep -c '^      - ')" = 4
check "build-only: reads the repository, nothing more" test "$(awk '/^permissions:$/ { on = 1; next } on && /^[a-z]/ { exit } on && !/^ *(#|$)/' "$BW" | tr -d ' \n')" = 'contents:read'
check "build-only: no job asks for more permissions" fails grep -Eq '^    permissions:' "$BW"
check "build-only: no secret, no token" fails grep -Eq 'secrets\.|GH_TOKEN|_TOKEN|github\.token' "$BW"
check "build-only: no signing key" fails grep -Eq 'import-signing-key|PKG_SIGNING_KEY|gpg --(sign|detach)' "$BW"
check "build-only: no publish, no mirror" fails grep -Eq 'publish-github|mirror-sync|publish-aarch64|make-repo|repo-add|codeberg' "$BW"
check "build-only: calls no other workflow" fails grep -Eq 'uses: \./\.github/workflows/|workflow_call|gh workflow' "$BW"
check "build-only: plans in would-build mode, over the change" bhas plan 'plan.sh --would-build --changed changed.txt testing'
check "build-only: the change is the pull request's merge against its base" bhas plan 'git diff --name-only HEAD^1 HEAD >changed.txt'
check "build-only: builds each planned kernel on its own runner" bhas build 'kernel: ${{ fromJSON(needs.plan.outputs.matrix) }}'
check "build-only: builds through build-packages.sh, as Packages does" bhas build 'build-packages.sh out --only "$KERNEL"'
check "build-only: and checks with verify.sh, as Packages does" bhas build 'hardware-kernels/verify.sh "$KERNEL" out/*.pkg.tar.zst'
check "build-only: the same build steps as Packages' build" test \
    "$(bjob build | grep -E '^ +(- )?run: bash packaging/')" = "$(job hardware-kernels-build | grep -E '^ +(- )?run: bash packaging/')"
check "build-only: its artifact is not one Packages' publish downloads" fails bhas build 'name: hardware-kernel-'
check "Packages: started by CI's runs only, never by this workflow" test "$(awk '/^  workflow_run:$/ { on = 1; next } on && /workflows:/ { print; exit }' "$WF" | tr -d ' ')" = 'workflows:[CI]'
check "Packages: its publish jobs run on main's CI, the schedule or by hand, never on a pull request" \
    test "$(awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$WF" | grep -E '^  [a-z_]+:' | tr -d ' \n')" = 'workflow_run:schedule:workflow_dispatch:'

printf 'hardware kernels: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
