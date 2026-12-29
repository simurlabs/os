#!/usr/bin/env bash
# ADR 0354: theme.json v1 through the real simurvan binary (SIMURVAN_BIN),
# in a throwaway home:
#   - `theme check` reads a theme.json (by path and by name) and names the
#     exact field of every error (`background.params.speed: must be 0.25–2`)
#   - a theme of one's own with a built-in's name wears over it: `theme
#     list` says "yours, over Night", `--json` marks it; a broken one falls
#     back to the built-in, says why, and leaves the reason in the state file
#   - `theme new --from-seed` and `--from-image` write a theme.json that
#     passes its own check (text 7:1, accent 4.5:1)
#   - `theme install` copies a folder or a git repository after checking it,
#     and refuses symlinks, files that run code and bad names; `theme
#     remove` takes only one's own themes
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
fails() { ! "$@" 2>/dev/null >/dev/null; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME=$TMP/home XDG_CONFIG_HOME=$TMP/home/.config XDG_STATE_HOME=$TMP/home/.local/state XDG_DATA_HOME=$TMP/home/.local/share
mkdir -p "$XDG_CONFIG_HOME/simurvan/themes"
OWN=$XDG_CONFIG_HOME/simurvan/themes

manifest() { # manifest <name> <display> [speed]
    cat <<EOF
{
  "schema": 1,
  "name": "$1",
  "display_name": "$2",
  "version": "1.0.0",
  "author": "Saman",
  "variant": "dark",
  "seed": { "accent": "#D9B66C", "base": "#16244F", "text": "#EEF1F8" },
  "background": {
    "kind": "shader",
    "shader": "lajvard-night",
    "params": { "speed": ${3:-1} },
    "period": 48,
    "still_at": 6
  }
}
EOF
}

# check by path: good and bad
mkdir -p "$TMP/src/forest"
manifest forest Forest >"$TMP/src/forest/theme.json"
out=$("$BIN" theme check "$TMP/src/forest/theme.json" 2>&1)
check "check a good theme.json" test $? -eq 0
check "check says ok" has "$out" "forest: ok"
mkdir -p "$TMP/src/bad"
manifest bad Bad 9 >"$TMP/src/bad/theme.json"
out=$("$BIN" theme check "$TMP/src/bad" 2>&1)
check "check a bad theme.json fails" test $? -ne 0
check "the error names the field" has "$out" "background.params.speed: must be 0.25–2"

# override + list
mkdir -p "$OWN/night"
manifest night "My Night" >"$OWN/night/theme.json"
out=$("$BIN" theme list 2>&1)
check "list marks the override" has "$out" "yours, over Night"
json=$("$BIN" theme list --json 2>/dev/null)
check "list --json is JSON" python3 -c 'import json,sys; json.loads(sys.argv[1])' "$json"
check "list --json marks the override" python3 -c '
import json,sys
l=json.loads(sys.argv[1]); n=[t for t in l if t["name"]=="night"]
assert len(n)==1, n
assert n[0]["over_builtin"] is True and n[0]["display_name"]=="My Night", n' "$json"

# a broken override falls back, says why, leaves the state file
manifest night "My Night" 9 >"$OWN/night/theme.json"
out=$("$BIN" theme check night 2>&1)
check "check night fails on the broken override" test $? -ne 0
check "check names the field" has "$out" "background.params.speed"
json=$("$BIN" theme list --json 2>"$TMP/err")
check "a broken override lists the built-in" python3 -c '
import json,sys
n=[t for t in json.loads(sys.argv[1]) if t["name"]=="night"][0]
assert n["display_name"]=="Night" and n["over_builtin"] is False and "speed" in n["fallback"], n' "$json"
"$BIN" theme render quickshell --theme night >/dev/null 2>"$TMP/err"
check "render falls back to the built-in" test $? -eq 0
check "and warns" grep -qF "background.params.speed" "$TMP/err"
check "the state file holds the reason" grep -qF "background.params.speed" "$XDG_STATE_HOME/simurvan/theme-error.json"
rm -rf "$OWN/night"

# new from seed / from image
out=$("$BIN" theme new anar --from-seed '#B5446E' 2>&1)
check "new --from-seed" test $? -eq 0
check "it wrote theme.json" test -f "$OWN/anar/theme.json"
check "it passes its check" "$BIN" theme check anar
out=$("$BIN" theme new anar --from-seed '#B5446E' 2>&1)
check "new never writes over a theme" test $? -ne 0
check "a bad seed is refused" fails "$BIN" theme new x --from-seed red
python3 - "$TMP/pic.png" <<'PY'
import struct, sys, zlib
w = h = 16
rows = b"".join(b"\0" + b"".join(bytes((0xD9, 0xB6, 0x6C) if x < 4 else (0x16, 0x24, 0x4F)) for x in range(w)) for _ in range(h))
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
out=$("$BIN" theme new picture --from-image "$TMP/pic.png" 2>&1)
check "new --from-image" test $? -eq 0
check "image theme passes its check" "$BIN" theme check picture

# Greptile on #414: a theme.json theme of one's own is copied as theme.json
out=$("$BIN" theme new anar-two --from anar 2>&1)
check "new --from a theme.json theme" test $? -eq 0
check "it copied theme.json" grep -qF '"name": "anar-two"' "$OWN/anar-two/theme.json"
check "the copy passes its check" "$BIN" theme check anar-two
# Greptile on #414: a plain-still theme's bundled pictures come along in a copy
mkdir -p "$OWN/anar/wallpapers" && printf 'x' >"$OWN/anar/wallpapers/1-anar.jpg"
"$BIN" theme new anar-three --from anar >/dev/null 2>&1
check "a copy keeps bundled pictures" test -f "$OWN/anar-three/wallpapers/1-anar.jpg"
# and an own theme of a built-in's name is copied from, not the built-in
mkdir -p "$OWN/night"
manifest night "My Night" >"$OWN/night/theme.json"
"$BIN" theme new night-two --from night >/dev/null 2>&1
check "new --from an override copies yours" grep -qF '"seed"' "$OWN/night-two/theme.json"
rm -rf "$OWN/night"

# install: a folder, a git repo, refusals
out=$("$BIN" theme install "$TMP/src/forest" 2>&1)
check "install a folder" test $? -eq 0
check "installed" test -f "$OWN/forest/theme.json"
check "installing again is refused" fails "$BIN" theme install "$TMP/src/forest"
# Greptile on #414: never over a single-file theme of that name either
mkdir -p "$TMP/src/dusk"
manifest dusk Dusk >"$TMP/src/dusk/theme.json"
touch "$OWN/dusk.toml"
check "install refuses over <name>.toml" fails "$BIN" theme install "$TMP/src/dusk"
check "nothing installed over it" test ! -e "$OWN/dusk"
rm -f "$OWN/dusk.toml"
mkdir -p "$TMP/src/runs"
manifest runs Runs >"$TMP/src/runs/theme.json"
echo 'os.execute("x")' >"$TMP/src/runs/neovim.lua"
out=$("$BIN" theme install "$TMP/src/runs" 2>&1)
check "a file that runs code is refused" test $? -ne 0
check "and named" has "$out" "neovim.lua"
check "nothing was installed" test ! -e "$OWN/runs"
mkdir -p "$TMP/src/link"
manifest link Link >"$TMP/src/link/theme.json"
ln -s /etc/passwd "$TMP/src/link/preview.png"
out=$("$BIN" theme install "$TMP/src/link" 2>&1)
check "a symlink is refused" test $? -ne 0
check "symlink named" has "$out" "symbolic link"
mkdir -p "$TMP/src/Bad_Name"
manifest Bad_Name Bad >"$TMP/src/Bad_Name/theme.json"
check "a bad name is refused" fails "$BIN" theme install "$TMP/src/Bad_Name"
check "a broken theme is refused" fails "$BIN" theme install "$TMP/src/bad"
if command -v git >/dev/null; then
    mkdir -p "$TMP/repo"
    manifest willow Willow >"$TMP/repo/theme.json"
    printf '*.json text\n' >"$TMP/repo/.gitattributes"
    git -C "$TMP/repo" init -q && git -C "$TMP/repo" add -A &&
        git -C "$TMP/repo" -c user.name=t -c user.email=t@t commit -qm t
    out=$("$BIN" theme install "file://$TMP/repo" 2>&1)
    check "install from git" test $? -eq 0
    check "git theme installed" test -f "$OWN/willow/theme.json"
    check "no .git came along" test ! -e "$OWN/willow/.git"
    check "no .gitattributes came along" test ! -e "$OWN/willow/.gitattributes"
    check "git installs the committed bytes" cmp -s "$TMP/repo/theme.json" "$OWN/willow/theme.json"

    manifest alder Alder >"$TMP/repo/theme.json"
    truncate -s 524289 "$TMP/repo/README.md"
    git -C "$TMP/repo" add -A &&
        git -C "$TMP/repo" -c user.name=t -c user.email=t@t commit -qm "test file limit"
    out=$("$BIN" theme install "file://$TMP/repo" 2>&1)
    check "git install refuses a file over its cap" test $? -ne 0
    check "git install names the oversized file" has "$out" "README.md: refused:"
    check "oversized git theme was not installed" test ! -e "$OWN/alder"

    rm "$TMP/repo/README.md"
    mkdir "$TMP/repo/wallpapers"
    for n in {1..64}; do
        printf '%s' "$n" >"$TMP/repo/wallpapers/$n-test.jpg"
    done
    git -C "$TMP/repo" add -A &&
        git -C "$TMP/repo" -c user.name=t -c user.email=t@t commit -qm "test file count"
    out=$("$BIN" theme install "file://$TMP/repo" 2>&1)
    check "git install enforces its file count" test $? -ne 0
    check "git install reports its count limit" has "$out" "holds more than 64 files"
    check "git theme over the count limit was not installed" test ! -e "$OWN/alder"
    check "rejected git install cleans up staging" test -z "$(find "$OWN" -name '.install-*' -print)"
fi

# remove
check "remove one's own" "$BIN" theme remove forest
check "it is gone" test ! -e "$OWN/forest"
check "a built-in cannot be removed" fails "$BIN" theme remove night
# CodeRabbit on #414: remove takes the theme lookup reads, nothing else: a
# single stray.toml is the theme when the stray/ folder beside it holds no
# theme file, so the folder (and what is in it) stays.
"$BIN" theme new stray-src --from night >/dev/null 2>&1
sed 's/^name = "stray-src"$/name = "stray"/' "$OWN/stray-src/colors.toml" >"$OWN/stray.toml"
rm -rf "$OWN/stray-src"
mkdir -p "$OWN/stray" && echo keep >"$OWN/stray/notes.txt"
check "the single file is the theme lookup finds" "$BIN" theme check stray
check "remove takes the file lookup found" "$BIN" theme remove stray
check "stray.toml is gone" test ! -e "$OWN/stray.toml"
check "the folder that was no theme is untouched" test -f "$OWN/stray/notes.txt"
check "nothing to remove then" fails "$BIN" theme remove stray
rm -rf "$OWN/stray"
# CodeRabbit on #414: removing the theme being worn puts on what stands
# behind it at once (the built-in of its name), not at the next login.
mkdir -p "$TMP/src/night"
manifest night "My Night" >"$TMP/src/night/theme.json"
"$BIN" theme install "$TMP/src/night" >/dev/null 2>&1
"$BIN" theme set night >/dev/null 2>&1
worn=$(cat "$XDG_CONFIG_HOME/simurvan/theme.json")
check "the override is worn" has "$worn" '"base": "#16244F"'
out=$("$BIN" theme remove night 2>&1)
check "remove the worn override" test $? -eq 0
check "the built-in is worn again now" grep -qF '"base": "#14171D"' "$XDG_CONFIG_HOME/simurvan/theme.json"

# CodeRabbit on #414: an earlier name checks the same own theme as its name
mkdir -p "$OWN/night"
manifest night "My Night" 9 >"$OWN/night/theme.json"
out=$("$BIN" theme check shab 2>&1)
check "check shab checks your broken Night" test $? -ne 0
check "and names its field" has "$out" "background.params.speed"
# CodeRabbit on #414: the fallback note is about the theme, under its name
rm -f "$XDG_STATE_HOME/simurvan/theme-error.json"
"$BIN" theme render quickshell --theme shab >/dev/null 2>&1
check "the note names night, not shab" grep -qF '"theme":"night"' "$XDG_STATE_HOME/simurvan/theme-error.json"
manifest night "My Night" >"$OWN/night/theme.json"
"$BIN" theme render quickshell --theme shab >/dev/null 2>&1
check "the note is cleared through the earlier name" test ! -e "$XDG_STATE_HOME/simurvan/theme-error.json"
# CodeRabbit on #414: the warning is said even with nowhere to keep it
manifest night "My Night" 9 >"$OWN/night/theme.json"
err=$(env -u HOME -u XDG_STATE_HOME "$BIN" theme render quickshell --theme night 2>&1 >/dev/null)
check "warned with no state location" has "$err" "background.params.speed"
rm -rf "$OWN/night"

# CodeRabbit on #414: a saved Appearance choice whose theme cannot be worn
# keeps its other choices; the theme falls back, nothing is overwritten.
mkdir -p "$TMP/src/pale"
manifest pale Pale >"$TMP/src/pale/theme.json"
"$BIN" theme install "$TMP/src/pale" >/dev/null 2>&1
"$BIN" appearance set --theme pale --gaps 12 >/dev/null 2>&1
manifest pale Pale 9 >"$OWN/pale/theme.json"
"$BIN" theme apply >/dev/null 2>"$TMP/err"
check "apply still works with the theme broken" test $? -eq 0
check "and says the theme was not worn" grep -qF "pale" "$TMP/err"
"$BIN" appearance set --border 2 >/dev/null 2>&1
check "an unrelated change keeps the theme" grep -qF '"theme": "pale"' "$XDG_CONFIG_HOME/simurvan/appearance.json"
check "and the other choices" grep -qF '"gaps": 12' "$XDG_CONFIG_HOME/simurvan/appearance.json"
check "the change itself is kept" grep -qF '"border": 2' "$XDG_CONFIG_HOME/simurvan/appearance.json"
check "a broken theme is still refused as a new choice" fails "$BIN" appearance set --theme pale
# Greptile on #414: an unrelated change is worn too, on the theme that can
# be worn (system.toml's), never lost on the broken one.
"$BIN" appearance set --border 3 >/dev/null 2>&1
check "an unrelated change applies with the theme broken" test $? -eq 0
check "and is worn now" grep -qF '"window_border": 3' "$XDG_CONFIG_HOME/simurvan/theme.json"
# Greptile on #414: remove re-applies when the theme it takes is the one
# actually worn after that fallback (system.toml names your Night).
mkdir -p "$TMP/src/night2/night"
manifest night "My Night" >"$TMP/src/night2/night/theme.json"
"$BIN" theme install "$TMP/src/night2/night" >/dev/null 2>&1
printf 'schema_version = 1\n[appearance]\ntheme = "night"\n' >"$XDG_CONFIG_HOME/simurvan/system.toml"
"$BIN" theme apply >/dev/null 2>&1
check "the fallback wears your Night" grep -qF '"base": "#16244F"' "$XDG_CONFIG_HOME/simurvan/theme.json"
"$BIN" theme remove night >/dev/null 2>&1
check "removing the Night actually worn puts the built-in on" grep -qF '"base": "#14171D"' "$XDG_CONFIG_HOME/simurvan/theme.json"
rm -f "$XDG_CONFIG_HOME/simurvan/system.toml"

printf 'theme_manifest: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
