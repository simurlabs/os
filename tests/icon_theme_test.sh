#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # bash -c and grep read their text as written
# The Yaru icon theme, the desktop's default icon theme (ADR 0236):
#  - packaging/yaru-icon-theme/PKGBUILD pins one release tag and its
#    SHA-256, names its licence (CC-BY-SA-4.0), depends on Adwaita and
#    hicolor, and is wired like the other own packages (x86_64 only, said
#    why);
#  - the defaults name it, with nothing naming another icon theme: GTK 3's
#    and GTK 4's settings.ini in /etc/xdg and the GSettings default
#    (org.gnome.desktop.interface icon-theme, compiled with the real
#    schema and read back), both installed by the package itself, so only
#    where the theme is, and the Simurvan desktop shell's QS_ICON_THEME,
#    set by the session only where the theme is installed;
#  - its tarball is fetched (or read from YARU_SOURCE_CACHE) and checked
#    against the SHA-256, the package is built and laid out by the
#    PKGBUILD's own build() and package(), and what it installs is the
#    icons alone, Yaru and Yaru-dark, with no dangling link, its licence
#    and authors, the two defaults, and an index.theme that inherits
#    Adwaita, then hicolor;
#  - names are looked up through the theme as the icon theme
#    specification says (the theme, what it inherits, hicolor): the icons
#    the shell's menu and Nautilus use are Yaru's, and a name Yaru lacks
#    but Adwaita has is Adwaita's, not missing.
#
#   tests/icon_theme_test.sh
#
# Needs curl, sha256sum, tar, python3, meson, sassc, glib-compile-resources,
# glib-compile-schemas, gsettings, Adwaita (/usr/share/icons/Adwaita) and
# GSettings' desktop schemas (org.gnome.desktop.interface): the CI line
# installs them (meson sassc glib2-devel adwaita-icon-theme
# gsettings-desktop-schemas). Its installed size is said.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PKG=$ROOT/packaging/yaru-icon-theme
CACHE=${YARU_SOURCE_CACHE:-${TMPDIR:-/tmp}/simurvan-yaru-sources}
SCHEMAS=${YARU_SCHEMA_DIR:-/usr/share/glib-2.0/schemas}
ICONS=${YARU_ICON_DIR:-/usr/share/icons}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fails=0
passed=0
ok() { printf 'ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
var() { bash -c 'source "$1"; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$PKG/PKGBUILD" "$1"; }

# The recipe.
[[ -f $PKG/PKGBUILD ]] || { echo "FAIL there is no $PKG/PKGBUILD"; exit 1; }
check "the recipe pins one release tag" test "$(var pkgver)" = 27.04.0
mapfile -t sources < <(var source)
mapfile -t sums < <(var sha256sums)
check "its sources: the release tarball of that tag, and the two defaults" bash -c '[[ $# == 3 && $1 == "yaru-icon-theme-27.04.0.tar.gz::"*"/archive/refs/tags/27.04.0.tar.gz" && $2 == settings.ini && $3 == 90_simurvan.gschema.override ]]' _ "${sources[@]}"
check "... each with its SHA-256" bash -c '[[ $# == 3 && $1 =~ ^[0-9a-f]{64}$ && $2 =~ ^[0-9a-f]{64}$ && $3 =~ ^[0-9a-f]{64}$ ]]' _ "${sums[@]}"
for i in 1 2; do
    check "the SHA-256 of ${sources[$i]} is the file's" test "$(sha256sum <"$PKG/${sources[$i]}" | cut -d' ' -f1)" = "${sums[$i]}"
done
check "a person's edit of GTK's settings is kept on upgrade (backup)" test "$(var backup | tr '\n' ' ')" = "etc/xdg/gtk-3.0/settings.ini etc/xdg/gtk-4.0/settings.ini "
check "the licence is the icons': CC-BY-SA-4.0" test "$(var license)" = CC-BY-SA-4.0
check "it depends on Adwaita and hicolor (the fallback)" test "$(var depends | tr '\n' ' ')" = "adwaita-icon-theme hicolor-icon-theme "
check "x86_64 only, and the recipe says why" bash -c 'test "$(bash -c "source \"\$1\"; echo \${arch[*]}" _ "$1")" = x86_64 && grep -q "aarch64 copy (ADR 0017)" "$1"' _ "$PKG/PKGBUILD"
check "it builds the icons and turns off every component that is on by default but gtk" bash -c '
    want="-Dicons=true -Dgtk=true -Dgnome-shell=false -Dgtksourceview=false -Dmetacity=false -Dsounds=false -Dsessions=false -Ddefault=true -Ddark=true -Daccent-colors="
    test "$(bash -c "source \"\$1\"; echo \${_meson_options[*]}" _ "$1")" = "$want"' _ "$PKG/PKGBUILD"
check "it is wired like the other own packages (build-packages, Packages, publish, ISO, image, step 9)" bash -c '
    cd "$1" &&
    grep -q "^if ((YARU)); then own_build yaru-icon-theme; fi$" packaging/build-packages.sh &&
    grep -q "simurvan-nvim yaru-icon-theme yay heroic-games-launcher; do" .github/workflows/packages.yml &&
    grep -q "^NEVER_SAME_BYTES=\".* yaru-icon-theme yay heroic-games-launcher\"$" packaging/publish-github.sh &&
    grep -q "^own_pkg yaru-icon-theme " iso/build.sh &&
    test "$(grep -c "simurvan-nvim yaru-icon-theme" iso/make-image.sh)" -eq 2 &&
    test "$(grep -c "\"yaru-icon-theme-\\?\"," crates/simurvan-install-core/src/steps.rs)" -eq 2' _ "$ROOT"

# The defaults: Yaru, and no other icon theme named.
check "GTK's settings.ini names Yaru" bash -c 'test "$(grep -v "^#" "$1")" = "$(printf "[Settings]\ngtk-icon-theme-name=Yaru")"' _ "$PKG/settings.ini"
OVERRIDE=$PKG/90_simurvan.gschema.override
check "the GSettings default names Yaru" bash -c 'test "$(grep -v "^#" "$1")" = "$(printf "[org.gnome.desktop.interface]\nicon-theme='"'"'Yaru'"'"'")"' _ "$OVERRIDE"
check "the package installs both for GTK 3 and 4 and the override for GSettings" bash -c '
    grep -qx "    install -Dm644 settings.ini \"\$pkgdir/etc/xdg/gtk-3.0/settings.ini\"" "$1" &&
    grep -qx "    install -Dm644 settings.ini \"\$pkgdir/etc/xdg/gtk-4.0/settings.ini\"" "$1" &&
    grep -qx "    install -Dm644 -t \"\$pkgdir/usr/share/glib-2.0/schemas\" 90_simurvan.gschema.override" "$1"' _ "$PKG/PKGBUILD"
check "the simurvan package names no icon theme for GTK or GSettings (the theme's package does, where it is)" \
    test -z "$(find "$ROOT/system" -path '*/gtk-[34].0/settings.ini' -o -name '*.gschema.override' | head -n 3)"
# The session sets QS_ICON_THEME=Yaru when /usr/share/icons/Yaru is there,
# and leaves it unset when not (run by Lua itself, with a stand-in hl).
ENV_LUA=$ROOT/system/usr/share/simurvan/hypr/env.lua
if command -v lua >/dev/null || command -v lua5.4 >/dev/null; then
    LUA=$(command -v lua || command -v lua5.4)
    mkdir -p -- "$work/with/usr/share/icons/Yaru" "$work/without"
    : >"$work/with/usr/share/icons/Yaru/index.theme"
    qs_env() { SIMURVAN_ROOT=$1 "$LUA" -e 'hl = { env = function(k, v) if k == "QS_ICON_THEME" then io.write(v) end end }' "$ENV_LUA"; }
    check "the shell's QS_ICON_THEME is Yaru where the theme is installed" test "$(qs_env "$work/with")" = Yaru
    check "... and unset where it is not" test -z "$(qs_env "$work/without")"
else
    bad "lua is needed to run env.lua"
fi
others=$(grep -rnE 'icon-theme-name|icon-theme=|QS_ICON_THEME|IconTheme ' "$ROOT/system" "$ROOT/shell" "$ROOT/iso/profile" 2>/dev/null | grep -vE "Yaru|^[^:]+:[0-9]+:\s*(#|--|//)")
check "nothing in system/, shell/ or the live system names another icon theme" test -z "$others"
[[ -z $others ]] || printf '  %s\n' "$others"

# The GSettings default, compiled with the real schema and read back.
if [[ -f $SCHEMAS/org.gnome.desktop.interface.gschema.xml ]] && command -v glib-compile-schemas >/dev/null && command -v gsettings >/dev/null; then
    mkdir -p -- "$work/schemas"
    cp -- "$SCHEMAS"/org.gnome.desktop.interface.gschema.xml "$SCHEMAS"/org.gnome.desktop.enums.xml "$work/schemas/" 2>/dev/null
    cp -- "$OVERRIDE" "$work/schemas/"
    check "the override compiles against the schema, strictly" glib-compile-schemas --strict "$work/schemas"
    got=$(GSETTINGS_SCHEMA_DIR=$work/schemas GSETTINGS_BACKEND=memory gsettings get org.gnome.desktop.interface icon-theme 2>&1)
    check "GSettings reads icon-theme as 'Yaru' (got $got)" test "$got" = "'Yaru'"
else
    bad "GSettings' desktop schemas, glib-compile-schemas and gsettings are needed ($SCHEMAS)"
fi

# The tarball, checked by its SHA-256, beside the recipe's own files, as
# makepkg lays out srcdir.
mkdir -p -- "$CACHE" "$work/src" "$work/pkg"
cp -- "$PKG/settings.ini" "$PKG/90_simurvan.gschema.override" "$work/src/"
file=${sources[0]%%::*} url=${sources[0]#*::}
if [[ ! -s $CACHE/$file ]]; then
    curl -fsSL --retry 3 --retry-delay 2 -o "$CACHE/$file.part" "$url" && mv -- "$CACHE/$file.part" "$CACHE/$file" ||
        echo "  cannot fetch $url"
fi
if [[ -s $CACHE/$file && $(sha256sum <"$CACHE/$file" | cut -d' ' -f1) == "${sums[0]}" ]]; then
    ok "the tarball was fetched and is its SHA-256"
else
    bad "the tarball was fetched and is its SHA-256"
    rm -f -- "$CACHE/$file"
    printf 'icon theme: %d passed, %d failed\n' "$passed" "$fails"
    exit 1
fi
tar -xzf "$CACHE/$file" -C "$work/src" || bad "the tarball unpacks"
src=$work/src/yaru-27.04.0
check "upstream says the icons are CC BY-SA 4.0" grep -q 'icon assets .* are licensed under the terms of the \[Creative Commons Attribution-ShareAlike 4.0 License\]' "$src/README.md"
check "upstream's meson options still have the names the recipe sets" bash -c '
    for o in icons gtk gnome-shell gtksourceview metacity sounds sessions default dark accent-colors; do
        grep -q "^option('"'"'$o'"'"'," "$1/meson_options.txt" || { echo "  no option $o"; exit 1; }
    done' _ "$src"

# Built and laid out by the PKGBUILD's own functions, as makepkg calls them.
if (
    set -e
    # shellcheck disable=SC1091
    source "$PKG/PKGBUILD"
    # shellcheck disable=SC2034  # read by package()
    srcdir=$work/src pkgdir=$work/pkg
    cd "$srcdir" && build >"$work/build.log" 2>&1
    cd "$srcdir" && package >"$work/package.log" 2>&1
); then
    ok "build() and package() run"
else
    bad "build() and package() run"
    tail -n 20 "$work/build.log" "$work/package.log" 2>/dev/null
fi
p=$work/pkg
check "it installs the icons alone (Yaru, Yaru-dark), its licence and authors, and the defaults" test "$(cd "$p" && find . -mindepth 1 -maxdepth 5 -not -path './usr/share/icons/*/*' | LC_ALL=C sort | tr '\n' ' ')" = \
    "./etc ./etc/xdg ./etc/xdg/gtk-3.0 ./etc/xdg/gtk-3.0/settings.ini ./etc/xdg/gtk-4.0 ./etc/xdg/gtk-4.0/settings.ini ./usr ./usr/share ./usr/share/glib-2.0 ./usr/share/glib-2.0/schemas ./usr/share/glib-2.0/schemas/90_simurvan.gschema.override ./usr/share/icons ./usr/share/icons/Yaru ./usr/share/icons/Yaru-dark ./usr/share/licenses ./usr/share/licenses/yaru-icon-theme ./usr/share/licenses/yaru-icon-theme/AUTHORS ./usr/share/licenses/yaru-icon-theme/LICENSE_CCBYSA "
check "the licence installed is CC BY-SA 4.0" bash -c 'head -n 1 "$1" | grep -qx "Attribution-ShareAlike 4.0 International"' _ "$p/usr/share/licenses/yaru-icon-theme/LICENSE_CCBYSA"
check "no link in it dangles" test -z "$(find "$p" -xtype l | head -n 3)"
check "Yaru inherits Adwaita, then hicolor" test "$(grep '^Inherits=' "$p/usr/share/icons/Yaru/index.theme")" = Inherits=Adwaita,hicolor
check "Yaru-dark inherits Yaru" test "$(grep '^Inherits=' "$p/usr/share/icons/Yaru-dark/index.theme")" = Inherits=Yaru,hicolor
size=$(find "$p" \( -type f -o -type l \) -printf '%s\n' | awk '{ s += $1 } END { print s + 0 }')
check "its installed size is said: $((size / 1048576)) MiB ($size bytes, $(find "$p" -type f | wc -l) files, $(find "$p" -type l | wc -l) links)" test "$size" -gt 0

# Looked up as the icon theme specification says: the theme, the themes it
# inherits (depth first), hicolor last. Adwaita from ICONS.
if [[ -f $ICONS/Adwaita/index.theme ]]; then
    lookup=$(python3 - "$p/usr/share/icons" "$ICONS" <<'PY'
import configparser, os, sys
dirs = sys.argv[1:]
def theme_dir(name):
    for d in dirs:
        if os.path.isfile(os.path.join(d, name, "index.theme")):
            return os.path.join(d, name)
def index(name):
    c = configparser.ConfigParser(interpolation=None, strict=False)
    c.read(os.path.join(theme_dir(name), "index.theme"))
    return c
def chain(name, seen):
    if name in seen or not theme_dir(name):
        return
    seen.append(name)
    for i in [x.strip() for x in index(name).get("Icon Theme", "Inherits", fallback="").split(",") if x.strip()]:
        chain(i, seen)
def find(icon, theme):
    order = []
    chain(theme, order)
    if "hicolor" not in order:
        order.append("hicolor")
    for t in order:
        td = theme_dir(t)
        if not td:
            continue
        c = index(t)
        for sub in [x for x in c.get("Icon Theme", "Directories", fallback="").split(",") if x]:
            for ext in ("png", "svg", "xpm"):
                f = os.path.join(td, sub, f"{icon}.{ext}")
                if os.path.exists(f):
                    return t
    return "missing"
print("chain", ",".join((lambda o: (chain("Yaru", o), o)[1])([])))
# The icons the shell's menu and bar fall back to, the file manager's, and
# Nautilus's own folders and places.
for icon in ["application-x-executable", "org.gnome.Nautilus", "folder", "user-home", "folder-documents",
             "folder-download", "user-trash", "utilities-terminal", "text-x-generic", "drive-harddisk"]:
    print("yaru", icon, find(icon, "Yaru"))
# A name Adwaita has and Yaru does not: the fallback.
def names(theme):
    out = set()
    for root, _, files in os.walk(theme_dir(theme)):
        out.update(f.rsplit(".", 1)[0] for f in files if f.endswith((".png", ".svg")))
    return out
only = sorted(names("Adwaita") - names("Yaru"))
print("adwaita-only", len(only), only[0] if only else "-", find(only[0], "Yaru") if only else "-")
PY
)
    # Yaru first, Adwaita right behind it, hicolor last. Between them comes
    # whatever Adwaita itself inherits (the snapshot's Adwaita inherits
    # AdwaitaLegacy), which is Adwaita's business, not ours.
    check "the lookup chain is Yaru, Adwaita (and what it inherits), hicolor ($(grep '^chain' <<<"$lookup" | cut -d' ' -f2))" bash -c 'grep -qxE "chain Yaru,Adwaita(,[A-Za-z0-9_-]+)*,hicolor" <<<"$1"' _ "$lookup"
    while read -r _ icon theme; do
        check "the shell's and Nautilus's icon $icon is Yaru's (found in $theme)" test "$theme" = Yaru
    done < <(grep '^yaru ' <<<"$lookup")
    read -r _ n name theme < <(grep '^adwaita-only ' <<<"$lookup")
    check "a name Yaru lacks and Adwaita has ($name, one of $n) is Adwaita's through Yaru" test "$theme" = Adwaita
else
    bad "Adwaita is needed in $ICONS for the fallback lookup (adwaita-icon-theme)"
fi

printf 'icon theme: %d passed, %d failed\n' "$passed" "$fails"
((fails == 0))
