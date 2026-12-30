#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # bash -c and grep read their text as written
# Heroic, the Games section's launcher for Epic, GOG and Amazon (ADR 0365):
#  - packaging/heroic-games-launcher/PKGBUILD repackages one upstream
#    release (GPL-3.0-only, which allows it), pinned by tag and SHA-256,
#    with its desktop entry pinned too; it installs to /opt/heroic with
#    /usr/bin/heroic, never a setuid chrome-sandbox (Electron's namespace
#    sandbox does the work), and is wired like the other own packages
#    (build-packages, Packages, publish; x86_64 only);
#  - with HEROIC_BUILD=1 (the Arch CI job, as root with makepkg): the
#    tarball is fetched and checked by makepkg, built by build-packages.sh
#    as its own build account, and the package holds what it should.
#
#   tests/heroic_package_test.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PKG=$ROOT/packaging/heroic-games-launcher
fails=0
passed=0
ok() { printf 'ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
var() { bash -c 'source "$1"; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$PKG/PKGBUILD" "$1"; }

[[ -f $PKG/PKGBUILD ]] || { echo "FAIL there is no $PKG/PKGBUILD"; exit 1; }
check "the recipe is Heroic's, pinned to one release" test "$(var pkgname) $(var pkgver)" = "heroic-games-launcher 2.22.4"
mapfile -t sources < <(var source)
mapfile -t sums < <(var sha256sums)
check "its sources: the release tarball of that tag, and its desktop entry" bash -c '[[ $# == 2 && $1 == "Heroic-2.22.4-linux-x64.tar.xz::https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/releases/download/v2.22.4/Heroic-2.22.4-linux-x64.tar.xz" && $2 == heroic.desktop ]]' _ "${sources[@]}"
check "... each with its SHA-256 (the tarball's as upstream publishes it)" bash -c '[[ $# == 2 && $1 == 81497c4e67d42905da5839a32be053c011eae35fb1fd5ec9441249b238d8f99b && $2 =~ ^[0-9a-f]{64}$ ]]' _ "${sums[@]}"
check "the desktop entry's SHA-256 is the file's" test "$(sha256sum "$PKG/heroic.desktop" | cut -d' ' -f1)" = "${sums[1]:-}"
check "the licence is Heroic's: GPL-3.0-only" test "$(var license)" = GPL-3.0-only
check "x86_64 only" test "$(var arch)" = x86_64
# legendary (Epic) and gogdl (GOG) ship as Python zip apps
# (#!/usr/bin/env python3) and the release bundles no interpreter.
mapfile -t deps < <(var depends)
check "it depends on python, which its Epic and GOG tools run on" bash -c '[[ " $* " == *" python "* ]]' _ "${deps[@]}"
check "no setuid chrome-sandbox" bash -c '! grep -Eq "chmod [0-7]*4[0-7]{3}|chmod u\+s" "$1" && grep -q "chmod 0755 \"\$pkgdir/opt/heroic/chrome-sandbox\"" "$1"' _ "$PKG/PKGBUILD"
check "nothing in the recipe runs as root or with sudo" bash -c '! grep -Eq "^[^#]*\b(sudo|doas|pkexec|runuser)\b" "$1"' _ "$PKG/PKGBUILD"
check "it is wired like the other own packages (build-packages, Packages, publish)" bash -c '
    cd "$1" &&
    grep -q "^if ((HEROIC)); then own_build heroic-games-launcher; fi$" packaging/build-packages.sh &&
    grep -q "|heroic-games-launcher|" packaging/build-packages.sh &&
    grep -q "yaru-icon-theme yay heroic-games-launcher; do" .github/workflows/packages.yml &&
    grep -q "^NEVER_SAME_BYTES=\".* yay heroic-games-launcher\"$" packaging/publish-github.sh' _ "$ROOT"
check "packaging/README.md has a row for it" grep -q '^| `packaging/heroic-games-launcher/PKGBUILD` |' "$ROOT/packaging/README.md"

if [[ ${HEROIC_BUILD:-0} == 1 ]]; then
    work=$(mktemp -d)
    trap 'rm -rf -- "$work"' EXIT
    if bash "$ROOT/packaging/build-packages.sh" "$work/out" --only heroic-games-launcher >"$work/build.log" 2>&1; then
        ok "build-packages.sh --only heroic-games-launcher builds it as its own build account"
    else
        tail -n 60 "$work/build.log"
        bad "build-packages.sh --only heroic-games-launcher builds it as its own build account"
    fi
    f=$(compgen -G "$work/out/heroic-games-launcher-2.22.4-1-x86_64.pkg.tar.zst" || :)
    check "the package is heroic-games-launcher 2.22.4-1" test -n "$f"
    if [[ -n $f ]]; then
        mkdir -p "$work/root"
        bsdtar -xf "$f" -C "$work/root"
        check "it holds /opt/heroic/heroic, /usr/bin/heroic, its desktop entry and icon" bash -c '
            test -x "$1/opt/heroic/heroic" -a -L "$1/usr/bin/heroic" -a -f "$1/usr/share/applications/heroic.desktop" -a -f "$1/usr/share/pixmaps/heroic.png"' _ "$work/root"
        check "its legendary and gogdl run on python3 (hence the dependency)" bash -c '
            n=0; while IFS= read -r f; do head -c 64 "$f" | grep -q "^#!/usr/bin/env python3" || exit 1; n=$((n + 1)); done < <(find "$1/opt/heroic" -type f \( -name legendary -o -name gogdl \)); ((n >= 2))' _ "$work/root"
        check "its chrome-sandbox is not setuid" bash -c '! test -u "$1/opt/heroic/chrome-sandbox"' _ "$work/root"
    fi
fi

echo "heroic package: $passed passed, $fails failed"
((fails == 0))
