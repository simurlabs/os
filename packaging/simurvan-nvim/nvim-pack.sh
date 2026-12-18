#!/usr/bin/env bash
# Lays out simurvan-nvim (ADR 0235) from its unpacked sources: used by its
# PKGBUILD and by tests/nvim_test.sh, so the test runs the editor on what
# the package installs.
#
#   nvim-pack.sh parsers SRCDIR OUT          compile each of _grammars into OUT/<lang>.so
#   nvim-pack.sh install SRCDIR PARSERS DEST lay out the package under DEST
#
# SRCDIR holds the sources as makepkg unpacks them (one directory per
# tarball); the lists of what is what are the PKGBUILD's _plugins
# ("dir:name") and _grammars ("lang:dir:subdir"). CC and CFLAGS are the
# caller's (makepkg's), cc and -O2 otherwise.
#
# Under DEST/usr/share/simurvan/nvim: pack/simurvan/opt/<name> for each
# plugin (its tests and CI files left out, its help indexed when nvim is
# here), parser/<lang>.so for each parser, and each plugin's licence in
# DEST/usr/share/licenses/simurvan-nvim.

set -Eeuo pipefail
shopt -s inherit_errexit nullglob

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly HERE
die() { printf 'nvim-pack: %s\n' "$*" >&2; exit 1; }

# shellcheck source=PKGBUILD
source "$HERE/PKGBUILD"

parsers() {
    local src=$1 out=$2 g lang dir sub d files
    mkdir -p -- "$out"
    for g in "${_grammars[@]}"; do
        IFS=: read -r lang dir sub <<<"$g"
        d=$src/$dir/$sub/src
        [[ -f $d/parser.c ]] || die "$lang: no $d/parser.c"
        files=("$d/parser.c")
        [[ -f $d/scanner.c ]] && files+=("$d/scanner.c")
        # shellcheck disable=SC2086  # CFLAGS is words
        ${CC:-cc} ${CFLAGS:--O2} -fPIC -shared -std=c11 -I "$d" -o "$out/$lang.so" "${files[@]}" ||
            die "$lang: the parser did not compile"
    done
}

install_pack() {
    local src=$1 built=$2 dest=$3 root p dir name lic g lang
    root=$dest/usr/share/simurvan/nvim
    install -d -- "$root/pack/simurvan/opt" "$root/parser" "$dest/usr/share/licenses/$pkgname"
    for p in "${_plugins[@]}"; do
        IFS=: read -r dir name <<<"$p"
        [[ -d $src/$dir ]] || die "$name: no $src/$dir"
        cp -r -- "$src/$dir" "$root/pack/simurvan/opt/$name"
        rm -rf -- "$root/pack/simurvan/opt/$name"/{tests,test,spec,.github,scripts,Makefile,.luarc.json,.stylua.toml,stylua.toml,flake.nix,flake.lock,Dockerfile}
        for lic in "$src/$dir"/LICEN[CS]E*; do
            install -Dm644 -- "$lic" "$dest/usr/share/licenses/$pkgname/$name-${lic##*/}"
        done
    done
    if command -v nvim >/dev/null; then
        for dir in "$root"/pack/simurvan/opt/*/doc; do
            nvim --clean --headless -c "helptags $dir" -c q >/dev/null 2>&1 ||
                die "cannot index the help in $dir"
        done
    fi
    for g in "${_grammars[@]}"; do
        IFS=: read -r lang _ <<<"$g"
        [[ -f $built/$lang.so ]] || die "$lang: no compiled parser in $built"
        install -Dm755 -- "$built/$lang.so" "$root/parser/$lang.so"
    done
    chmod -R u+rwX,go+rX,go-w -- "$root"
}

case ${1:-} in
    parsers) (($# == 3)) || die "usage: $0 parsers SRCDIR OUT"; parsers "$2" "$3" ;;
    install) (($# == 4)) || die "usage: $0 install SRCDIR PARSERS DEST"; install_pack "$2" "$3" "$4" ;;
    *) die "usage: $0 parsers SRCDIR OUT | install SRCDIR PARSERS DEST" ;;
esac
