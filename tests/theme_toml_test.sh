#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0381: theme.toml through the real simurvan binary (SIMURVAN_BIN), in
# a throwaway home:
#   - a name and three seeds are a whole theme: `theme check` passes it and
#     `theme apply` writes all nineteen app files from it
#   - `theme check` names a failing role pair, where it is drawn, its ratio
#     and the nearest lightness-only fix; `--fix` writes it into the
#     author's theme.toml (comments kept), `--dry-run` writes nothing
#   - a theme that does not read is worn (lifted where it does not read,
#     ADR 0399), with a notice kept for the shell and shown once per theme
#     (ADR 0417); `theme check` says it as a notice and fails only with
#     --strict; `theme.strict` in system.toml wears the built-in instead
#   - `theme migrate` writes a theme.json theme as theme.toml, the same
#     nineteen files after it; a built-in only with --dry-run
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
if [[ ! -x $BIN ]]; then
    echo "FAIL: no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)" >&2
    exit 1
fi
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks_line() { ! grep -qxE -- "$2" <<<"$1"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME=$TMP/home XDG_CONFIG_HOME=$TMP/home/.config XDG_STATE_HOME=$TMP/home/.local/state XDG_DATA_HOME=$TMP/home/.local/share
unset WAYLAND_DISPLAY XDG_RUNTIME_DIR
OWN=$XDG_CONFIG_HOME/simurvan/themes
mkdir -p "$OWN"

level1() { # level1 <name>
    printf 'name = "%s"\n\n[seed]\nbase   = "#141A17"\ntext   = "#E6EEE8"\naccent = "#7FD1A0"\n' "$1"
}

# Level 1: three seeds, a whole theme, nineteen files.
mkdir -p "$OWN/forest"
level1 forest >"$OWN/forest/theme.toml"
out=$("$BIN" theme check forest 2>&1)
check "a Level 1 theme passes: $out" has "$out" "forest: ok"
"$BIN" theme apply --theme forest --force >"$TMP/apply" 2>&1
check "apply wears it" test $? -eq 0
n=$(grep -c '^wrote ' "$TMP/apply")
check "all nineteen app files written ($n)" test "$n" -ge 19
check "the shell's file is the theme's" grep -qF '"name": "forest"' "$XDG_CONFIG_HOME/simurvan/theme.json"

# A copy of a theme.toml without display_name takes the title asked for
# (Greptile on #466).
"$BIN" theme new moss --from forest --title "Moss Light" >"$TMP/new" 2>&1
check "theme new --from a theme.toml writes one: $(cat "$TMP/new")" test -f "$OWN/moss/theme.toml"
check "the copy wears the title asked for" grep -qxF 'display_name = "Moss Light"' "$OWN/moss/theme.toml"
json=$("$BIN" theme list --json 2>/dev/null)
check "and is listed by it" python3 -c '
import json,sys
n=[t for t in json.loads(sys.argv[1]) if t["name"]=="moss"][0]
assert n["display_name"]=="Moss Light", n' "$json"
rm -rf "$OWN/moss"

# A pair that does not read: said, then fixed in the author's own file.
mkdir -p "$OWN/faint"
{ level1 faint; printf '\n[colors]\n# quiet, as I like it\nmuted = "#4A524D"\n'; } >"$OWN/faint/theme.toml"
out=$("$BIN" theme check faint 2>&1)
check "a faint muted is a notice, never a refusal (ADR 0399)" test $? -eq 0
# shellcheck disable=SC2016 # the child's own $1
check "check --strict fails a faint muted" bash -c '! "$1" theme check --strict faint >/dev/null 2>&1' _ "$BIN"
check "it names the role pair" has "$out" "muted on "
check "it says where it is drawn" has "$out" "drawn in the shell"
check "it says the ratio needed" has "$out" "needs 4.5:1"
check "it says the nearest fix" has "$out" "fix: colors.muted #4A524D -> #"
before=$(cat "$OWN/faint/theme.toml")
"$BIN" theme check --fix --dry-run faint >"$TMP/dry" 2>&1
check "--dry-run writes nothing" test "$before" = "$(cat "$OWN/faint/theme.toml")"
check "--dry-run prints the fixed file" grep -qF '# quiet, as I like it' "$TMP/dry"
# Checked --strict after the fix (Greptile on #483): a notice exits 0, so
# only --strict says whether the repair is whole.
out=$("$BIN" theme check --fix --strict faint 2>&1)
check "--fix mends it: $out" test $? -eq 0
check "--fix says what it changed" has "$out" "fixed colors.muted: #4A524D -> #"
check "the comment is kept" grep -qF '# quiet, as I like it' "$OWN/faint/theme.toml"
check "the file passes now, strictly" "$BIN" theme check --strict faint

# --fix reports as `theme check` does, films included (Greptile on #466):
# fixed colours never make a theme with unchecked films `ok`.
mkdir -p "$OWN/filmy/wallpapers"
{ level1 filmy; printf '\n[colors]\nmuted = "#4A524D"\n\n[background]\nkind = "video"\nloop = "loop.mp4"\npath = "wallpapers/1-filmy.jpg"\n'; } >"$OWN/filmy/theme.toml"
printf 'not a film' >"$OWN/filmy/loop.mp4"
printf 'x' >"$OWN/filmy/wallpapers/1-filmy.jpg"
out=$(SIMURVAN_FFMPEG=$TMP/no-ffmpeg "$BIN" theme check --fix filmy 2>&1)
check "--fix says the films were skipped: $out" has "$out" "films: skipped: ffmpeg not installed"
check "--fix never says ok with films unchecked: $out" lacks_line "$out" "filmy: ok.*"
same=$(SIMURVAN_FFMPEG=$TMP/no-ffmpeg "$BIN" theme check filmy 2>&1)
check "--fix's last word is theme check's" test "$(tail -n 2 <<<"$out")" = "$(tail -n 2 <<<"$same")"

# A theme whose own colours do not read is worn, lifted, said and kept
# for the shell, and shown once: switching between two such themes, trying
# each on and choosing it again and again, never raises its notification
# again (ADR 0417: one note per theme). Strict wears the built-in.
mkdir -p "$OWN/night" "$OWN/mire"
{ level1 night; printf '\n[colors]\nmuted = "#4A524D"\n'; } >"$OWN/night/theme.toml"
{ level1 mire; printf '\n[colors]\nmuted = "#3E4642"\n'; } >"$OWN/mire/theme.toml"
stub=$TMP/stub
mkdir -p "$stub"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s"\n' "$TMP/notified" >"$stub/notify-send"
chmod +x "$stub/notify-send"
desk() { WAYLAND_DISPLAY=wayland-test PATH="$stub:$PATH" "$BIN" "$@"; }
note=$XDG_STATE_HOME/simurvan/theme-error.json
err=$(desk theme render quickshell --theme night 2>&1 >"$TMP/qs")
check "a theme that does not read is worn" grep -qF '"muted": "#4A524D"' "$TMP/qs"
check "and said: $err" has "$err" "muted on "
check "the notice is kept for the shell" grep -qF '"using":"yours"' "$note"
for t in mire night mire night; do
    desk theme render quickshell --theme "$t" --chosen >/dev/null 2>&1
    desk theme apply "$t" >/dev/null 2>&1
done
shown=$(wc -l <"$TMP/notified" 2>/dev/null || echo 0)
check "each theme's notice is shown once, never again on a switch ($shown): $(cat "$TMP/notified" 2>/dev/null)" test "$shown" -eq 2
check "both themes' notices are kept" python3 -c '
import json,sys
n=json.load(open(sys.argv[1]))
assert sorted(n) == ["mire","night"] and all(v["using"]=="yours" for v in n.values()), n' "$note"
# ADR 0399: worn, and lifted where it does not read.
"$BIN" theme apply night >/dev/null 2>&1
check "theme apply wears it" test -s "$XDG_CONFIG_HOME/simurvan/theme.json"
# shellcheck disable=SC2016 # the child's own $1
check "worn lifted: the faint muted is not what is worn" bash -c '! grep -qF "\"muted\": \"#4A524D\"" "$1"' _ "$XDG_CONFIG_HOME/simurvan/theme.json"
json=$("$BIN" theme list --json 2>/dev/null)
check "the Themes room offers it with its notice" python3 -c '
import json,sys
n=[t for t in json.loads(sys.argv[1]) if t["name"]=="night"][0]
assert n["over_builtin"] is True and "muted on" in (n["notice"] or ""), n' "$json"
mkdir -p "$XDG_CONFIG_HOME/simurvan"
printf 'schema_version = 1\n[theme]\nstrict = true\n' >"$XDG_CONFIG_HOME/simurvan/system.toml"
"$BIN" theme render quickshell --theme night >"$TMP/qs" 2>/dev/null
check "strict wears the built-in Night" grep -qF '"base": "#14171D"' "$TMP/qs"
check "and keeps why" grep -qF '"using":"built-in"' "$note"
rm -f "$XDG_CONFIG_HOME/simurvan/system.toml"
rm -rf "$OWN/night" "$OWN/mire"

# Migrate a theme.json theme: the same files after it.
mkdir -p "$OWN/dusk"
cat >"$OWN/dusk/theme.json" <<'EOF'
{"schema":1,"name":"dusk","display_name":"Dusk","version":"1.0.0","author":"Saman",
 "variant":"dark","seed":{"accent":"#E8A87C","base":"#1B1D2B","text":"#D8D4E0"},
 "colors":{"turquoise":"#6FC3C9"},
 "background":{"kind":"shader","shader":"lajvard-night","params":{"speed":0.6}}}
EOF
targets="hyprland foot fuzzel quickshell mako hyprlock nvim gtk4 gtk3 btop bat fzf lazygit mpv imv lazydocker zed qt qutebrowser"
mkdir -p "$TMP/before" "$TMP/after"
for t in $targets; do "$BIN" theme render "$t" --theme dusk >"$TMP/before/$t" 2>/dev/null; done
out=$("$BIN" theme migrate dusk 2>&1)
check "migrate writes theme.toml: $out" test -f "$OWN/dusk/theme.toml"
check "and keeps theme.json" test -f "$OWN/dusk/theme.json"
for t in $targets; do "$BIN" theme render "$t" --theme dusk >"$TMP/after/$t" 2>/dev/null; done
check "every app's file is the same byte for byte" diff -r "$TMP/before" "$TMP/after"
check "the theme.toml keeps its shader" grep -qF 'shader = "lajvard-night"' "$OWN/dusk/theme.toml"
out=$("$BIN" theme migrate dusk 2>&1)
check "migrating again says so" has "$out" "theme.toml already"
out=$("$BIN" theme migrate night --dry-run 2>/dev/null)
check "a built-in is a theme.toml already (ADR 0400): $out" has "$out" "night: theme.toml already"
"$BIN" theme migrate night >/dev/null 2>&1
check "migrating a built-in writes nothing" test ! -e "$OWN/night"

echo "theme toml: $PASS passed, $FAIL failed"
test "$FAIL" -eq 0
