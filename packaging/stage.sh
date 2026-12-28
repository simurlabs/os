#!/usr/bin/env bash
# Lay out everything the simurvan package installs under DESTDIR. The one
# definition of where simurvan's files live (ADR 0028): used by the package
# (packaging/simurvan/PKGBUILD) and by the VM tests that build a system by
# hand.
#
#   packaging/stage.sh DESTDIR SIMURVAN_BINARY
#
# Everything Simurvan owns lives in /usr/share/simurvan, by purpose: bin/
# (its programs, 755), config/, hypr/, greeter/, shell/, themes/, boot/,
# fonts/, skel/, all sealed with MANIFEST.sha256 so `simurvan doctor`
# notices any change. Outside it only what a tool reads in its own place:
# systemd units, pacman hooks, /etc files, /usr/bin/simurvan, the license
# and docs, and two real copies (Plymouth's theme and the console fonts,
# which mkinitcpio copies into the initramfs and doctor checks against
# boot/plymouth and fonts/). /usr/lib/simurvan holds only links into bin/
# and config/, so systems and callers from before keep working.
#
# The binary must run on this machine: it renders the theme files.

set -Eeuo pipefail
shopt -s inherit_errexit

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly ROOT
DEST=${1:?DESTDIR}
BIN=${2:?simurvan binary}

die() { printf 'stage: %s\n' "$*" >&2; exit 1; }
[[ -x $BIN ]] || die "$BIN is not executable"

share=$DEST/usr/share/simurvan

install -Dm755 -- "$BIN" "$DEST/usr/bin/simurvan"
# System files: modes are set here, never taken from the checkout.
(cd "$ROOT/system" && find . -type f -print0) | while IFS= read -r -d '' f; do
    f=${f#./}
    case $f in
        usr/share/simurvan/bin/*) mode=755 ;;
        *) mode=644 ;;
    esac
    install -Dm"$mode" -- "$ROOT/system/$f" "$DEST/$f"
done

# The repository section of pacman.conf, kept current by the package's
# install script (a promoted channel or a new mirror reaches installed
# systems with the next update).
install -Dm755 -- "$ROOT/packaging/pacman-repo.sh" "$share/bin/pacman-repo"
# Downloads a transaction's packages before it runs (ADR 0019); `simurvan
# update` calls it before its snapshot.
install -Dm755 -- "$ROOT/packaging/pacman-fetch.sh" "$share/bin/pacman-fetch"
install -Dm644 -- "$ROOT/packaging/repo.conf" "$share/config/repo.conf"
# The base set every machine is held to (ADR 0222): `simurvan update`
# reads it, as this package left it, right after its own transaction.
# baseline.conf, its units and /etc files, is under system/ already.
install -Dm644 -- "$ROOT/installer/packages/base.txt" "$share/packages/base.txt"

cp -r -- "$ROOT/shell" "$share/shell"
# The moving wallpapers' shaders (ADR 0355), built here so nothing
# compiles at login: shell/shaders/<id>.frag to <id>.frag.qsb beside it,
# for every graphics API Qt may pick. The package build requires qsb
# (SIMURVAN_REQUIRE_QSB=1, qt6-shadertools); a hand-built test system
# without it gets no .qsb, and the wallpaper keeps its still.
qsb=$(command -v qsb || command -v qsb6 || true)
[[ -n $qsb || ! -x /usr/lib/qt6/bin/qsb ]] || qsb=/usr/lib/qt6/bin/qsb
if [[ -n $qsb ]]; then
    for f in "$share"/shell/shaders/*.frag; do
        "$qsb" --glsl "100es,120,150" --hlsl 50 --msl 12 -o "$f.qsb" "$f" >/dev/null || die "qsb could not build ${f##*/}"
    done
elif [[ ${SIMURVAN_REQUIRE_QSB:-0} == 1 ]]; then
    die "qsb not found (qt6-shadertools): the moving wallpapers' shaders cannot be built"
fi
install -d -- "$share/themes" "$share/nvim/themes"
# Built-in themes with a theme.json (ADR 0355) first, so the theme files
# rendered below read this package's copy, never one installed on the
# build machine.
for j in "$ROOT"/themes/*/theme.json; do
    [[ -e $j ]] || continue
    t=${j%/theme.json}
    t=${t##*/}
    install -Dm644 -- "$j" "$share/themes/$t/theme.json"
done
export SIMURVAN_SHARE_THEMES=$share/themes
for t in night porcelain lapis soar calm sunrise lagoon valley dawn sunset; do
    "$BIN" theme render quickshell --theme "$t" --output "$share/themes/$t.json"
    # Simurvan's Neovim (ADR 0235) before the person's first theme apply
    # writes ~/.config/simurvan/nvim-theme.lua.
    "$BIN" theme render nvim --theme "$t" --output "$share/nvim/themes/$t.lua"
    # Every app's file (ADR 0237), named as `simurvan theme apply` names
    # it in the home: the bashrc's fallback for fzf and LazyGit on an
    # account that has never logged in to the desktop (one used over SSH
    # only), and each app's look before the first theme apply.
    install -d -- "$share/themes/apps/$t"
    for a in gtk4:gtk-4.css gtk3:gtk-3.css btop:simurvan.theme bat:simurvan.tmTheme fzf:fzf-theme lazygit:lazygit-theme.yml mpv:simurvan-theme.conf \
        imv:imv-config lazydocker:lazydocker.yml zed:zed.json qt:qt6ct.conf qutebrowser:qutebrowser.py; do
        "$BIN" theme render "${a%%:*}" --theme "$t" --output "$share/themes/apps/$t/${a#*:}"
    done
done
# Each theme's folder (ADR 0283): its colors.toml (and preview.png, when
# it has one) in /usr/share/simurvan/themes/<name>/; its pictures,
# themes/<name>/wallpapers/<n>-<stem>.jpg, where they have always been,
# /usr/share/simurvan/wallpapers/<stem>.jpg, which is the path theme.json
# gives the shell and the lock screen (ADR 0231).
for d in "$ROOT"/themes/*/; do
    t=${d%/}
    t=${t##*/}
    install -Dm644 -- "$d/colors.toml" "$share/themes/$t/colors.toml"
    if [[ -f $d/preview.png ]]; then
        install -Dm644 -- "$d/preview.png" "$share/themes/$t/preview.png"
    fi
    for f in "$d"wallpapers/*.jpg; do
        [[ -e $f ]] || continue
        b=${f##*/}
        install -Dm644 -- "$f" "$share/wallpapers/${b#*-}"
    done
done
install -Dm644 -- "$ROOT/docs/KEYBINDINGS.md" "$DEST/usr/share/doc/simurvan/KEYBINDINGS.md"
install -Dm644 -- "$ROOT/docs/EDITOR.md" "$DEST/usr/share/doc/simurvan/EDITOR.md"
install -Dm644 -- "$ROOT/LICENSE" "$DEST/usr/share/licenses/simurvan/LICENSE"

# Real copies where mkinitcpio and Plymouth look (a link there could
# dangle inside the initramfs).
for f in "$share"/boot/plymouth/*; do
    install -Dm644 -- "$f" "$DEST/usr/share/plymouth/themes/simurvan/${f##*/}"
done
for f in "$share"/fonts/*.psf.gz; do
    install -Dm644 -- "$f" "$DEST/usr/share/kbd/consolefonts/${f##*/}"
done
# Simurvan Symbols (ADR 0326), where fontconfig looks for every font: the
# lock screen draws its fingerprint with it. A real copy, like the others.
for f in "$share"/fonts/*.ttf; do
    install -Dm644 -- "$f" "$DEST/usr/share/fonts/simurvan/${f##*/}"
done

# The old home of the programs, for one transition (ADR 0028 decision 3).
install -d -- "$DEST/usr/lib/simurvan"
for p in greeter session firstboot setup-user console-font pacman-fetch; do
    ln -sfn -- "../../share/simurvan/bin/$p" "$DEST/usr/lib/simurvan/$p"
done
ln -sfn -- ../../share/simurvan/bin/pacman-repo "$DEST/usr/lib/simurvan/pacman-repo.sh"
ln -sfn -- ../../share/simurvan/config/repo.conf "$DEST/usr/lib/simurvan/repo.conf"
for l in "$DEST"/usr/lib/simurvan/*; do
    [[ -e $l ]] || die "the link ${l#"$DEST"} points nowhere"
done

find "$share" -type d -exec chmod 755 {} +
find "$share" -type f ! -path "$share/bin/*" -exec chmod 644 {} +
find "$share/bin" -type f -exec chmod 755 {} +
# The manifest is built outside $share: inside, find would list it.
tmp=$(mktemp)
(cd "$share" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) >"$tmp"
grep -q 'MANIFEST' -- "$tmp" && die "the manifest lists itself"
install -m644 -- "$tmp" "$share/MANIFEST.sha256"
rm -f -- "$tmp"
