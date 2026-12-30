#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # bash -c and grep read their text as written
# yay, the terminal's AUR helper (ADR 0362):
#  - packaging/yay/PKGBUILD pins one release tag and its SHA-256, names
#    its licence (GPL-3.0-or-later), depends on pacman and git, fetches its
#    Go modules checked against go.sum, keeps every Go cache under $srcdir
#    (the build account's HOME is not its own), and is wired like the other
#    own packages (build-packages, Packages, publish, ISO, image, step 9;
#    x86_64 only, said why);
#  - nothing of Simurvan calls it: not the menu (the AUR stays out of it,
#    ADR 0258), not `simurvan update`;
#  - with YAY_BUILD=1 (the Arch CI job, as root with makepkg): the
#    tarball is fetched and checked against the SHA-256 by makepkg, built
#    by build-packages.sh as its own build account (its go installed
#    there), and the package holds /usr/bin/yay, which says the pinned
#    version, its man page and its completions.
#
#   tests/yay_package_test.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PKG=$ROOT/packaging/yay
fails=0
passed=0
ok() { printf 'ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
var() { bash -c 'source "$1"; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$PKG/PKGBUILD" "$1"; }

[[ -f $PKG/PKGBUILD ]] || { echo "FAIL there is no $PKG/PKGBUILD"; exit 1; }
check "the recipe is yay's, pinned to one release tag" test "$(var pkgname) $(var pkgver)" = "yay 13.1.1"
mapfile -t sources < <(var source)
mapfile -t sums < <(var sha256sums)
check "its one source is the release tarball of that tag" bash -c '[[ $# == 1 && $1 == "yay-13.1.1.tar.gz::https://github.com/Jguer/yay/archive/v13.1.1.tar.gz" ]]' _ "${sources[@]}"
check "... with its SHA-256" bash -c '[[ $# == 1 && $1 =~ ^[0-9a-f]{64}$ ]]' _ "${sums[@]}"
check "the licence is yay's: GPL-3.0-or-later" test "$(var license)" = GPL-3.0-or-later
check "it depends on pacman and git" test "$(var depends | tr '\n' ' ')" = "pacman>6.1 git "
check "it is built with go" test "$(var makedepends)" = "go>=2:1.27"
check "its Go modules are checked against go.sum (-mod=readonly, go mod verify)" bash -c '
    grep -qF -- "-mod=readonly -modcacherw" "$1" && grep -qx "    go mod verify" "$1"' _ "$PKG/PKGBUILD"
check "every Go cache stays under \$srcdir (prepare, build and package)" test "$(grep -c 'GOCACHE="$srcdir/gocache"' "$PKG/PKGBUILD")" -eq 3
check "nothing in the recipe runs as root or with sudo" bash -c '! grep -v "^optdepends=" "$1" | grep -Eq "^[^#]*\b(sudo|doas|pkexec|runuser)\b"' _ "$PKG/PKGBUILD"
check "its check() runs the built yay and holds its version" grep -q '\./yay --version | grep -q "^yay v$pkgver "' "$PKG/PKGBUILD"
check "x86_64 only, and the recipe says why" bash -c 'test "$(bash -c "source \"\$1\"; echo \${arch[*]}" _ "$1")" = x86_64 && grep -q "aarch64 copy (ADR" "$1"' _ "$PKG/PKGBUILD"
check "it is wired like the other own packages (build-packages, Packages, publish, ISO, image, step 9)" bash -c '
    cd "$1" &&
    grep -q "^if ((YAY)); then own_build yay; fi$" packaging/build-packages.sh &&
    grep -q "|yay|" packaging/build-packages.sh &&
    grep -q "simurvan-nvim yaru-icon-theme yay heroic-games-launcher; do" .github/workflows/packages.yml &&
    grep -q "^NEVER_SAME_BYTES=\".* yay heroic-games-launcher\"$" packaging/publish-github.sh &&
    grep -q "^own_pkg yay \"\${SIMURVAN_YAY_CACHE:-}\"$" iso/build.sh &&
    grep -q "pkgs/yay-\[0-9\]\*.pkg.tar" iso/build.sh &&
    test "$(grep -c "yaru-icon-theme yay" iso/make-image.sh)" -eq 2 &&
    grep -q "SIMURVAN_YAY_CACHE: /var/cache/simurvan-yay" .github/workflows/iso-e2e.yml &&
    test "$(grep -c "\"yay-\\?\"," crates/simurvan-install-core/src/steps.rs)" -eq 2' _ "$ROOT"
check "the menu and the simurvan commands never run yay (the AUR stays out of the menu, ADR 0258)" bash -c '
    ! grep -rqE "\"yay\"" "$1/shell" &&
    ! grep -rqE "Command::new\(\"yay\"\)|(output|live|run)\(\"yay\"" "$1/crates/simurvan-cli/src" "$1/crates/simurvan-system/src"' _ "$ROOT"
check "packaging/README.md has a row for it" grep -q '^| `packaging/yay/PKGBUILD` |' "$ROOT/packaging/README.md"

if [[ ${YAY_BUILD:-0} == 1 ]]; then
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    if bash "$ROOT/packaging/build-packages.sh" "$work/out" --only yay >"$work/build.log" 2>&1; then
        ok "build-packages.sh --only yay builds it as its own build account"
    else
        tail -n 60 "$work/build.log"
        bad "build-packages.sh --only yay builds it as its own build account"
    fi
    f=$(compgen -G "$work/out/yay-13.1.1-1-x86_64.pkg.tar.zst" || :)
    check "the package is yay 13.1.1-1" test -n "$f"
    if [[ -n $f ]]; then
        mkdir -p "$work/root"
        bsdtar -xf "$f" -C "$work/root"
        # makepkg's zipman (on in makepkg.conf's OPTIONS) gzips man pages.
        check "it holds /usr/bin/yay, its man page and completions" bash -c '
            test -x "$1/usr/bin/yay" -a -f "$1/usr/share/man/man8/yay.8.gz" -a -f "$1/usr/share/bash-completion/completions/yay" -a -f "$1/usr/share/zsh/site-functions/_yay" -a -f "$1/usr/share/fish/vendor_completions.d/yay.fish"' _ "$work/root"
        check "the built yay says its pinned version" bash -c '"$1/usr/bin/yay" --version | grep -q "^yay v13.1.1 "' _ "$work/root"
        check "its size is said: $(du -sh "$work/root/usr/bin/yay" | cut -f1)" true
    fi
fi

printf '%d passed, %d failed\n' "$passed" "$fails"
((fails == 0))
