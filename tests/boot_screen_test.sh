#!/usr/bin/env bash
# From power-on to the installer, and to the installed system's login, the
# screen shows the Simurgh on Zafaran night and nothing of Arch (ADR 0070).
# Checks the committed files; the ISO E2E checks the screens themselves
# (tests/e2e/check_splash.py). No root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PLY=$ROOT/system/usr/share/simurvan/boot/plymouth
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
refuse() { local name=$1; shift; if "$@" >/dev/null 2>&1; then bad "$name (was accepted)"; else ok; fi; }

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# --- the boot screen -----------------------------------------------------------
check "the theme draws the Simurgh" grep -q 'Image("simurgh.png")' "$PLY/simurvan.script"
check "its images are the ones make-boot-art.py drew (boot-art.sha256)" \
    bash -c "cd '$ROOT' && grep -v '^#' packaging/art/boot-art.sha256 | sha256sum -c --strict --quiet"
check "the Simurgh is drawn at each height the script lays it out at" python3 - "$PLY" <<'PY'
import re, struct, sys
# The PNG's own header (IHDR), not PIL: CI's Shell job runs on the
# runner's python3, which has no PIL.
def height(path):
    with open(path, "rb") as f:
        head = f.read(24)
    assert head[:8] == b"\x89PNG\r\n\x1a\n" and head[12:16] == b"IHDR", path
    return struct.unpack(">I", head[20:24])[0]
d = sys.argv[1]
script = open(d + "/simurvan.script").read()
ladder = [int(h) for h in re.findall(r"LADDER\[\d+\] = (\d+);", script)]
heights = (480, 600, 720, 768, 800, 864, 900, 960, 1024, 1050, 1080, 1200, 1280, 1440, 1600, 1800, 2000, 2160, 2400, 2880)
want = sorted({int(h * 0.34) for h in heights})
assert ladder == want, (ladder, want)
assert f"LADDER_N = {len(ladder)};" in script
for i, h in enumerate(ladder):
    for name in (f"simurgh-{h}.png", f"gilt-{h}.png"):
        assert f'"{name}"' in script, name
        got = height(f"{d}/{name}")
        assert got == h, (name, got)
PY
check "every image of the theme and of the login screen has its sum" bash -c "
    diff <(cd '$ROOT' && ls shell/greeter/art/*.png shell/greeter/art/*.svg system/usr/share/simurvan/boot/limine.png system/usr/share/simurvan/boot/plymouth/*.png) \
         <(grep -v '^#' '$ROOT/packaging/art/boot-art.sha256' | awk '{print \$2}')"
# ADR 0072: the login screen's bird is the boot screen's artwork, drawn
# from its SVG at the screen's pixels; the passphrase field is the login
# field's own art, byte for byte.
check "the login screen draws the bird from the artwork's own paths" bash -c "
    p=\$(grep -o 'd=\"M[^\"]*\"' '$ROOT/docs/assets/simurgh/simurgh.svg' | head -n1)
    grep -qF \"\$p\" '$ROOT/shell/greeter/art/simurgh.svg' && grep -qF \"\$p\" '$ROOT/shell/greeter/art/gilt.svg'"
check "in saffron and in gilt" bash -c "grep -q 'fill=\"#D9B66C\"' '$ROOT/shell/greeter/art/simurgh.svg' && grep -q 'fill=\"#F0D79C\"' '$ROOT/shell/greeter/art/gilt.svg'"
# ADR 0179: the boot screen draws the login screen's dots from one sheet of
# every dot size (dots.png); the wing's feathers and sheets (ADR 0083) are
# gone with it. Its hairlines are the login screen's.
for f in mote line line-ember; do
    check "the login screen's $f.png is the boot screen's" cmp -s "$ROOT/shell/greeter/art/$f.png" "$PLY/$f.png"
done
refuse "the passphrase is asked with no word (no prompt text, no dots)" \
    grep -nE 'Image\("(prompt|bullet)\.png"\)' "$PLY/simurvan.script"
check "the passphrase field: the hairline, its ember and the dots" bash -c "
    grep -q 'Image(\"line.png\")' '$PLY/simurvan.script' && grep -q 'Image(\"line-ember.png\")' '$PLY/simurvan.script' &&
    grep -q 'Image(\"dots.png\")' '$PLY/simurvan.script' && grep -q 'dot_sprite\[i\].SetImage(dot_image);' '$PLY/simurvan.script'"
check "no image the theme does not use (no feather, no wing sheet, no glint)" bash -c "
    ! compgen -G '$PLY/feather*.png' && ! compgen -G '$PLY/wing-*.png' &&
    ! compgen -G '$ROOT/shell/greeter/art/feather*.png' && test ! -e '$ROOT/shell/greeter/art/glint.png'"
# Audit UI-16: one name, one thing. A name the script makes a Sprite is
# never also an array: `lit = Sprite(); lit[i] = 0;` worked only because
# Plymouth's Sprite is an extend chain that holds an empty hash of its own
# (script-object.c, script_obj_hash_get_element); on a plain native
# object the same index would replace the sprite with a hash and the
# bird's body would vanish. The dots are dot_sprite[], each a Sprite.
check "UI-16: no Sprite is also used as an array" python3 - "$PLY/simurvan.script" <<'PY'
import re, sys
code = "\n".join(l.split("#", 1)[0] for l in open(sys.argv[1]))
sprites = set(re.findall(r"(?m)^\s*([A-Za-z_]\w*)\s*=\s*Sprite\s*\(\s*\)\s*;", code))
assert "halo" in sprites, sprites
both = sorted(n for n in sprites if re.search(r"(?<![\w.])" + n + r"\s*\[", code))
sys.exit(f"both a Sprite and an array: {both}" if both else 0)
PY
check "UI-16: the dots are made once, DOTS_CAP Sprites in dot_sprite[]" bash -c "
    grep -q 'dot_sprite\[i\] = Sprite();' '$PLY/simurvan.script' && grep -qx 'DOTS_CAP = 32;' '$PLY/simurvan.script'"
# ADR 0072, 2026-12-10: the boot screen's passphrase field is the login
# screen's, the Simurgh and one quiet field: no lock.
refuse "no lock on the passphrase field (outside comments)" bash -c "grep -vE '^[[:space:]]*#' '$PLY/simurvan.script' | grep -nE '\\block(_source)?\\b|lock\\.png'"
check "no lock image in the theme" test ! -e "$PLY/lock.png"
# ADR 0179: no light crosses the bird at a key; once a passphrase is asked
# the screen is still.
refuse "no glint at a key (ADR 0179)" grep -nE 'glint' "$PLY/simurvan.script"
check "the ask stills the bird (still = 1; hold())" python3 - "$PLY/simurvan.script" <<'PY'
import re, sys
code = "\n".join(l.split("#", 1)[0] for l in open(sys.argv[1]))
pw = re.search(r"fun password_callback\(prompt, count\) \{\n(.*?)\n\}", code, re.S).group(1)
assert re.search(r"if \(!asking\) \{.*?still = 1;\s*hold\(\);", pw, re.S), pw
PY
# The field where the login screen has it (shell/greeter/Zafaran.js), laid
# out from the login screen's bird (its width w and height h), every edge on
# a whole pixel. ADR 0179: the dots' row 0.36 of the bird's height under it,
# the line 1.9 dots under the row, 0.66 of the bird wide, one length.
field_matches() {
    local f=$PLY/simurvan.script z=$ROOT/shell/greeter/Zafaran.js
        grep -qF 'local.s = Math.Min(local.uh * 0.34 / 719, local.uw * 0.5 / 747);' "$f" &&
        grep -qF 'const s = Math.min(height * 0.34 / birdH, width * 0.5 / birdW);' "$z" &&
        grep -qF 'var birdW = 747;' "$z" && grep -qF 'var birdH = 719;' "$z" &&
        grep -qF 'local.y = Math.Int(local.uh / 2 - local.h / 2 - local.uh * 0.03);' "$f" &&
        grep -qF 'y = Math.floor(height / 2 - h / 2 - height * 0.03);' "$z" &&
        grep -qF 'local.dot = Math.Max(DOT_MIN, round(local.w * 0.026));' "$f" && grep -qF 'const dot = Math.max(6, Math.round(w * 0.026));' "$z" &&
        grep -qx 'DOT_MIN = 6;' "$f" &&
        grep -qF 'local.step = round(local.dot * 2);' "$f" && grep -qF 'const dotStep = Math.round(dot * 2);' "$z" &&
        grep -qF 'local.dy = local.y + local.h + round(local.h * 0.36);' "$f" && grep -qF 'const dotY = y + h + Math.round(h * 0.36);' "$z" &&
        grep -qF 'local.lw = round(local.w * 0.66);' "$f" && grep -qF 'const lineW = Math.round(w * 0.66);' "$z" &&
        grep -qF 'local.ly = local.dy + round(local.dot * 1.9);' "$f" && grep -qF 'lineY: dotY + Math.round(dot * 1.9),' "$z" &&
        grep -qF 'dots_max = Math.Min(DOTS_CAP, Math.Int((local.lw - local.dot) / local.step) + 1);' "$f" &&
        grep -qF 'dotsMax: Math.floor((lineW - dot) / dotStep) + 1,' "$z" &&
        grep -qF 'local.left = round(field_cx - ((local.n - 1) * dot_step + dot_size) / 2);' "$f" &&
        grep -qF 'const left = Math.round(width / 2 - ((n - 1) * l.dotStep + l.dot) / 2);' "$z" &&
        grep -qx 'LINE_ALPHA = 0.6;' "$f" && grep -qx 'var lineAlpha = 0.6;' "$z"
}
check "the passphrase field is laid out as the login field" field_matches
# ADR 0179: the count reaches the screen only as the number of dots, never
# more than the line holds, and turns a wrong ask's ember off.
# shellcheck disable=SC2016 # the script's own text
check "the count reaches the screen only as the dots' number" python3 - "$PLY/simurvan.script" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
code = "\n".join(l.split("#", 1)[0] for l in text.splitlines())
uses = [l.strip() for l in code.splitlines() if re.search(r"\bcount\b", l)]
allowed = {"fun password_callback(prompt, count) {", "typed = count;", "if (count != typed) {"}
bad = [u for u in uses if u not in allowed]
assert not bad, bad
typed = [l.strip() for l in code.splitlines() if re.search(r"\btyped\b", l)]
ok = {"typed = 0;", "typed = count;", "if (count != typed) {", "local.n = Math.Min(typed, dots_max);", "answered = typed > 0;",
      "} else if (asking && typed == 0 && !wrong && !hint_on) {"}
bad = [u for u in typed if u not in ok]
assert not bad, bad
PY
check "the dots' sheet is make-boot-art.py's, every size from DOT_MIN to DOT_MAX" python3 - "$ROOT" <<'PY'
import importlib.util, struct, sys
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("a", root + "/packaging/art/make-boot-art.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
ply = root + "/system/usr/share/simurvan/boot/plymouth"
script = open(ply + "/simurvan.script").read()
assert f"DOT_MIN = {a.DOT_MIN};" in script and f"DOT_MAX = {a.DOT_MAX};" in script
head = open(ply + "/dots.png", "rb").read(24)
w, h = struct.unpack(">II", head[16:24])
assert (w, h) == ((a.DOT_MAX - a.DOT_MIN + 1) * a.DOT_MAX, a.DOT_MAX), (w, h)
# Every screen of the bird's ladder, at its scale, wants a dot the sheet
# holds and no more dots than DOTS_CAP.
for height in a.SCREEN_HEIGHTS:
    k = max(1, int(height / 900))
    lay = a.greeter_layout(height * 16 / 9 / k, height / k)
    assert a.DOT_MIN <= k * lay["dot"] <= a.DOT_MAX, (height, lay["dot"])
    assert lay["dotsMax"] <= 32, (height, lay["dotsMax"])
PY
refuse "nothing is turned at boot (Plymouth's rotation is bilinear and clips)" grep -nE '\.Rotate\(' "$PLY/simurvan.script"
check "the installed system lays the boot screen out in its own pixels too (DeviceScale=1)" \
    grep -qF 'pub const PLYMOUTHD_CONF: &str = "[Daemon]\nTheme=simurvan\nShowDelay=30\nDeviceScale=1\n";' "$ROOT/crates/simurvan-install-core/src/steps.rs"
check "the real script in real Plymouth: tests/boot_dots_test.sh (its own job)" bash -c "
    test -x '$ROOT/tests/boot_dots_test.sh' && grep -qF 'bash tests/boot_dots_test.sh' '$ROOT/.github/workflows/ci.yml'"
refuse "the theme draws no name, bar or text" \
    grep -nE 'wordmark|SetBootProgress.*bar|Image\("(light|thread)\.png"\)' "$PLY/simurvan.script"
# ADR 0328: Plymouth's font sets one thing, the name of a disk other than
# Simurvan's root, which no image can carry; every other word is drawn.
check "Plymouth's font sets only another disk's name" python3 - "$PLY/simurvan.script" <<'PY'
import sys
code = "\n".join(l.split("#", 1)[0] for l in open(sys.argv[1]).read().splitlines())
uses = [l.strip() for l in code.splitlines() if "Image.Text" in l]
assert uses == ['disk_image = Image.Text(disk, 0.941, 0.843, 0.612, 1, "Sans " + hint_px + "px");'], uses
PY
# ADR 0091: the login screen's Caps Lock hint, drawn for each size by
# make-boot-art.py, asked only while a passphrase is asked and never once a
# screen has gone (the keyboard Plymouth's script asks may have gone with
# it).
check "the Caps Lock words are the login screen's (Zafaran.js, Hairline.qml, make-boot-art.py)" bash -c "
    z='$ROOT/shell/greeter/Zafaran.js' q='$ROOT/shell/greeter/Hairline.qml' a='$ROOT/packaging/art/make-boot-art.py' f='$PLY/simurvan.script'
    grep -qF 'return [caps ? \"Caps Lock\" : \"\",' \"\$z\" && grep -q '^HINT_WORDS = \"Caps Lock\" ' \"\$a\" &&
    grep -qF 'font.pixelSize: Math.max(10, Math.round(field.layout.dot * 1.35))' \"\$q\" &&
    grep -q '^HINT_SHARE = 1.35 ' \"\$a\" && grep -q '^HINT_MIN = 10\$' \"\$a\" &&
    grep -qF 'local.px = local.k * Math.Max(10, round(local.dot * 1.35));' \"\$f\" &&
    grep -qF 'y: field.layout.lineY + Math.round(field.layout.dot * 1.2)' \"\$q\" &&
    grep -q '^HINT_DROP = 1.2 ' \"\$a\" &&
    grep -qF 'local.drop = local.k * round(local.dot * 1.2);' \"\$f\" &&
    grep -qF 'font.letterSpacing: 1' \"\$q\" && grep -q '^HINT_TRACK = 1 ' \"\$a\" &&
    grep -qF 'font.family: \"Inter\"' \"\$q\" && grep -qF 'color: Z.gilt' \"\$q\" &&
    grep -qF 'opacity: says !== \"\" && !field.going ? 0.85 : 0' \"\$q\" &&
    grep -q '^HINT_OPACITY = 0.85 ' \"\$a\" && grep -qx 'HINT_OPACITY = 0.85;' \"\$f\" &&
    grep -qF 'local.k = Math.Int(Math.Max(1, screen_h / 900));' \"\$f\" && grep -qF 'return max(1, height // 900)' \"\$a\""
check "the hint's images are the ones the script names, at the sizes and scales it reads" python3 - "$ROOT" <<'PY'
import importlib.util, re, struct, sys
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("a", root + "/packaging/art/make-boot-art.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
ply = root + "/system/usr/share/simurvan/boot/plymouth"
script = open(ply + "/simurvan.script").read()
rows = re.findall(r'HINT_PX\[(\d+)\] = (\d+); HINT_K\[\d+\] = (\d+); HINT_W\[\d+\] = ([0-9.]+); '
                  r'HINT_DX\[\d+\] = (\d+); HINT_DY\[\d+\] = (\d+); HINT_FILE\[\d+\] = "([^"]+)";', script)
ladder = a.hint_ladder()
assert [(int(r[1]), int(r[2]), r[6]) for r in rows] == [(px, k, f"caps-{px}.png") for px, k in ladder], rows
assert [int(r[0]) for r in rows] == list(range(len(ladder)))
assert f"HINT_N = {len(rows)};" in script
for r in rows:
    head = open(f"{ply}/{r[6]}", "rb").read(24)
    w, h = struct.unpack(">II", head[16:24])
    # The ink inside the text box, as wide as the words at that size.
    assert 0 <= int(r[4]) and int(r[4]) + w <= float(r[3]) + 1 and h <= int(r[1]) * 1.2, (r, w, h)
import glob, os
assert sorted(os.path.basename(p) for p in glob.glob(ply + "/caps-*.png")) == sorted(r[6] for r in rows)
# The nine sizes of tests/boot_caps_test.sh each have their words drawn.
for size in ("800x600", "1024x768", "1366x768", "1920x1080", "2560x1440", "2560x1600", "3840x2160", "3440x1440", "1200x1920"):
    g = a.hint_geometry(*(int(v) for v in size.split("x")))
    assert (g["px"], g["k"]) in ladder, (size, g)
PY
check "Caps Lock is asked only while a passphrase is asked, and never once a screen has gone" python3 - "$PLY/simurvan.script" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
code = "\n".join(l.split("#", 1)[0].rstrip() for l in text.splitlines())
assert code.count("GetCapslockState") == 1, code.count("GetCapslockState")
body = re.search(r"fun caps_hint\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert re.search(r"if \(asking\) \{\s*if \(caps_known\) \{\s*if \(Plymouth\.GetCapslockState\(\)\) \{", body), body
# caps_known starts true and is only ever made false, when a screen goes.
assert [l.strip() for l in code.splitlines() if re.match(r"\s*caps_known\s*=", l)] == ["caps_known = 1;", "caps_known = 0;"]
hot = re.search(r"fun hotplug_callback\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert re.search(r"if \(local\.n < screens\) \{\s*caps_known = 0;", hot), hot
assert "Plymouth.SetDisplayHotplugFunction(hotplug_callback);" in code
# Asked at each frame and at each key; the hint goes with the ask and at quit.
refresh = re.search(r"fun refresh_callback\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert "caps_hint();" in refresh
pw = re.search(r"fun password_callback\(prompt, count\) \{\n(.*?)\n\}", code, re.S).group(1)
assert pw.rstrip().endswith("field_draw();\n    caps_hint();"), pw
for fn in ("field_hide", "quit_callback"):
    b = re.search(r"fun " + fn + r"\(\) \{\n(.*?)\n\}", code, re.S).group(1)
    assert "hint_show(0);" in b, fn
# Shown or not, at once: never faded.
show = re.search(r"fun hint_show\(on\) \{\n(.*?)\n\}", code, re.S).group(1)
assert "hint.SetOpacity(HINT_OPACITY);" in show and "hint.SetOpacity(0);" in show, show
PY
check "the real script in real Plymouth with Caps Lock: tests/boot_caps_test.sh (CI's Arch job)" bash -c "
    test -x '$ROOT/tests/boot_caps_test.sh' && grep -qF 'bash tests/boot_caps_test.sh' '$ROOT/.github/workflows/ci.yml'"
# ADR 0328: the ask says what it asks ("Disk passphrase", quieter than
# Caps Lock, which takes its row), the keymap it types in (its letters past
# the line, written into the initramfs' copy by simurvan-boot-keymap), a
# wrong passphrase in the login screen's words' row, and the disk opening
# until the root is mounted.
check "ADR 0328: the ask's words and the keymap's letters are make-boot-art.py's, at the sizes the script reads" python3 - "$ROOT" <<'PY'
import importlib.util, re, struct, sys, glob, os
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("a", root + "/packaging/art/make-boot-art.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
ply = root + "/system/usr/share/simurvan/boot/plymouth"
script = open(ply + "/simurvan.script").read()
hint = a.hint_ladder()
words = a.words_ladder()
def dims(f):
    head = open(f"{ply}/{f}", "rb").read(24)
    return struct.unpack(">II", head[16:24])
for key, name in (("ASK", "ask"), ("OPEN", "opening")):
    rows = re.findall(key + r'_W\[(\d+)\] = ([0-9.]+); ' + key + r'_DX\[\d+\] = (\d+); ' + key + r'_DY\[\d+\] = (\d+); '
                      + key + r'_FILE\[\d+\] = "([^"]+)";', script)
    assert [r[4] for r in rows] == [f"{name}-{px}.png" for px, _ in hint], (key, rows)
    assert [int(r[0]) for r in rows] == list(range(len(hint)))
    for r in rows:
        w, h = dims(r[4])
        assert int(r[2]) + w <= float(r[1]) + 1, r
    assert sorted(os.path.basename(p) for p in glob.glob(f"{ply}/{name}-*.png")) == sorted(r[4] for r in rows)
assert len(re.findall(r"HINT_H\[\d+\] = \d+;", script)) == len(hint)
rows = re.findall(r'WORDS_PX\[(\d+)\] = (\d+); WORDS_K\[\d+\] = (\d+); WRONG_W\[\d+\] = ([0-9.]+); WRONG_DX\[\d+\] = (\d+); '
                  r'WRONG_DY\[\d+\] = (\d+); WRONG_FILE\[\d+\] = "([^"]+)";', script)
assert [(int(r[1]), int(r[2]), r[6]) for r in rows] == [(px, k, f"wrong-{px}.png") for px, k in words], rows
assert f"WORDS_N = {len(rows)};" in script
assert sorted(os.path.basename(p) for p in glob.glob(f"{ply}/wrong-*.png")) == sorted(r[6] for r in rows)
stems = re.findall(r'TAG_CELL\[(\d+)\] = (\d+); TAG_PAD\[\d+\] = (\d+); TAG_STEM\[\d+\] = "([^"]+)";', script)
assert [s[3] for s in stems] == [f"tag-{px}-" for px, _ in hint], stems
for i, (_, cell, _, stem) in enumerate(stems):
    for c in a.TAG_LETTERS:
        w, h = dims(f"{stem}{c}.png")
        assert w == int(cell), (stem, c, w, cell)
assert len(re.findall(r"TAG_ADV\[\d+\] = \d+;", script)) == 26 * len(hint)
assert len(glob.glob(f"{ply}/tag-*.png")) == 26 * len(hint)
# The tests' sizes each have their words drawn.
for size in ("1366x768", "1920x1080", "2560x1440", "3840x2160", "1200x1920"):
    w, h = (int(v) for v in size.split("x"))
    assert (a.words_geometry(w, h)["px"], a.words_geometry(w, h)["k"]) in words, size
PY
check "ADR 0328: the words and their light are the login screen's (Greeter.qml, Hairline.qml, Zafaran.js)" bash -c "
    a='$ROOT/packaging/art/make-boot-art.py' f='$PLY/simurvan.script' q='$ROOT/shell/greeter/Hairline.qml' z='$ROOT/shell/greeter/Zafaran.js'
    grep -qF ': \"Wrong password\";' '$ROOT/shell/greeter/Conversation.js' && grep -q '^WRONG_WORDS = \"Wrong passphrase\" ' \"\$a\" &&
    grep -qF 'var parchment = \"#B4AFA5\";' \"\$z\" && grep -q '^PARCHMENT = (0xB4, 0xAF, 0xA5) ' \"\$a\" &&
    grep -qF 'font.pixelSize: Math.max(12, Math.round(field.layout.dot * 1.55))' \"\$q\" && grep -q '^WORDS_SHARE = 1.55 ' \"\$a\" &&
    grep -qF 'local.wpx = local.k * Math.Max(12, round(local.dot * 1.55));' \"\$f\" &&
    grep -qF 'font.letterSpacing: 0.5' \"\$q\" && grep -q '^WORDS_TRACK = 0.5 ' \"\$a\" &&
    grep -qF 'opacity: field.words !== \"\" && !field.going ? 0.9 : 0' \"\$q\" && grep -q '^WORDS_OPACITY = 0.9 ' \"\$a\" && grep -qx 'WORDS_OPACITY = 0.9;' \"\$f\" &&
    grep -qF 'hint.height + Math.round(field.layout.dot * 0.5)' \"\$q\" && grep -qF 'words_gap = local.k * round(local.dot * 0.5);' \"\$f\" &&
    grep -q '^ASK_OPACITY = 0.55 ' \"\$a\" && grep -qx 'SAYS_OPACITY = 0.55;' \"\$f\" &&
    grep -q '^TAG_OPACITY = 0.5\$' \"\$a\" && grep -qx 'TAG_OPACITY = 0.5;' \"\$f\""
check "ADR 0328: the root's ask is told by the volume the installer names (simurvan)" bash -c "
    grep -qF 'pub const MAPPER: &str = \"simurvan\";' '$ROOT/crates/simurvan-install-core/src/steps.rs' &&
    grep -qF 'if (prompt.SubString(local.open + 1, local.to - 1) == \"simurvan\") {' '$PLY/simurvan.script'"
check "ADR 0328: the theme as packaged names no keymap (the initramfs' copy does)" \
    test "$(grep -c '^BOOT_KEYMAP = ' "$PLY/simurvan.script")-$(grep -c '^BOOT_KEYMAP = "";$' "$PLY/simurvan.script")" = 1-1
check "ADR 0328: the opening ends with the root mounted, another ask, or Plymouth quitting" python3 - "$PLY/simurvan.script" <<'PY'
import re, sys
code = "\n".join(l.split("#", 1)[0].rstrip() for l in open(sys.argv[1]).read().splitlines())
assert "Plymouth.SetRootMountedFunction(root_mounted_callback);" in code
rm = re.search(r"fun root_mounted_callback\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert "opening_until = t;" in rm, rm
pw = re.search(r"fun password_callback\(prompt, count\) \{\n(.*?)\n\}", code, re.S).group(1)
assert re.search(r"if \(opening\) \{\s*opening = 0;\s*spark_hide\(\);", pw), pw
q = re.search(r"fun quit_callback\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert "opening = 0;" in q and "field_hide();" in q, q
assert re.search(r"^OPEN_MAX = 60;$", code, re.M) and re.search(r"^OPEN_FADE = 0.4;$", code, re.M)
od = re.search(r"fun opening_draw\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert re.search(r"if \(opening_until < 0 && local\.age >= OPEN_MAX\) \{\s*opening_until = t;", od), od
assert "local.fade = 1 - (t - opening_until) / OPEN_FADE;" in od, od
# Another screen while it opens: the line and its words laid out again.
assert re.search(r"if \(field_w != screen_w \|\| field_h != screen_h\) \{\s*field_layout\(\);\s*says_draw\(\);", od), od
# The next disk's ask right after an answer (no normal screen between):
# the passphrase before it counts as given in, never as wrong.
assert re.search(r"if \(asking && prompt != asking_for\) \{\s*answered = typed > 0;\s*answered_for = asking_for;\s*asking = 0;", pw), pw
refresh = re.search(r"fun refresh_callback\(\) \{\n(.*?)\n\}", code, re.S).group(1)
assert refresh.index("opening_draw();") < refresh.index("if (still) {"), refresh
PY
kh=$ROOT/system/etc/initcpio/install/simurvan-boot-keymap
keymap_hook() {
    local dir=$1 conf=$2 theme
    theme=$dir/usr/share/plymouth/themes/simurvan
    mkdir -p "$theme" && cp "$PLY/simurvan.script" "$theme/"
    printf '%s' "$conf" >"$dir/vconsole.conf"
    BUILDROOT=$dir SIMURVAN_VCONSOLE=$dir/vconsole.conf bash -c ". '$kh'; build" && grep '^BOOT_KEYMAP = ' "$theme/simurvan.script"
}
khd=$(mktemp -d)
check "ADR 0328: simurvan-boot-keymap writes the console's keymap into the initramfs' copy" \
    test "$(keymap_hook "$khd/a" $'FONT=simurvan\nKEYMAP=us\n')" = 'BOOT_KEYMAP = "us";'
check "... the last KEYMAP=, quotes taken off" \
    test "$(keymap_hook "$khd/b" $'KEYMAP=us\nKEYMAP="de-latin1"\n')" = 'BOOT_KEYMAP = "de-latin1";'
check "... a keymap with other signs reaches the script as none" \
    test "$(keymap_hook "$khd/c" $'KEYMAP=us";x="\n')" = 'BOOT_KEYMAP = "";'
check "... no Plymouth theme in the image: nothing done" \
    bash -c "mkdir -p '$khd/d' && BUILDROOT='$khd/d' bash -c \". '$kh'; build\" && test -z \"\$(ls -A '$khd/d')\""
check "... the theme in the system untouched" grep -qx 'BOOT_KEYMAP = "";' "$PLY/simurvan.script"
rm -rf -- "$khd"
check "ADR 0328: mkinitcpio runs it after every hook, Plymouth's too (a drop-in read after simurvan.conf)" \
    grep -qx 'HOOKS+=(simurvan-boot-keymap)' "$ROOT/system/etc/mkinitcpio.conf.d/zz-simurvan-boot-keymap.conf"
check "ADR 0328: the real script in real Plymouth: tests/boot_passphrase_test.sh (CI's Arch job)" bash -c "
    test -x '$ROOT/tests/boot_passphrase_test.sh' && grep -qF 'bash tests/boot_passphrase_test.sh' '$ROOT/.github/workflows/ci.yml'"
check "the screen is Zafaran night, rgb(26, 29, 36)" bash -c "
    grep -qx 'Window.SetBackgroundTopColor(0.102, 0.114, 0.141);' '$PLY/simurvan.script' &&
    grep -qx 'Window.SetBackgroundBottomColor(0.102, 0.114, 0.141);' '$PLY/simurvan.script'"
check "the art's licence is docs/assets/simurgh/LICENSE, the same bytes" \
    cmp -s "$ROOT/docs/assets/simurgh/LICENSE" "$PLY/LICENSE"
check "the art is drawn from docs/assets/simurgh/simurgh.svg" \
    grep -q 'docs/assets/simurgh/simurgh.svg' "$ROOT/packaging/art/make-boot-art.py"
SPLASH=$ROOT/tests/e2e/check_splash.py
SHOTS=$ROOT/tests/fixtures/shots
check "the E2E knows the Simurgh on the night (a 1920x1080 VM)" python3 "$SPLASH" "$SHOTS/boot-screen-simurgh.png"
for s in boot-screen-name boot-screen text-login-night black greeter-gpu; do
    refuse "the E2E does not take $s for the boot screen" python3 "$SPLASH" "$SHOTS/$s.png"
done

# --- one night from the Simurgh to the installer and the login -------------------
night='vt.default_red=26 vt.default_grn=29 vt.default_blu=36'
check "the installed system's console black is Zafaran night (steps.rs QUIET)" \
    grep -q "^pub const QUIET: &str = \".* $night\";" "$ROOT/crates/simurvan-install-core/src/steps.rs"
check "console-night paints Zafaran night" \
    test "$(bash "$ROOT/system/usr/share/simurvan/bin/console-night" --pixel)" = 241d1a0a
# Audit UI-15: console-night paints only a DRM driver's own framebuffer
# (its fbdev emulation, off the screen while Plymouth draws through DRM).
# Without a DRM driver (efifb, vesafb, plymouth.use-simpledrm=0) Plymouth
# draws through its frame-buffer renderer into /dev/fb0 itself: that
# buffer is the screen, holds the bird, and is never the all-zero one the
# paint is for; painting it would put the flat night over the bird before
# the retained splash. Told apart as Plymouth tells them apart
# (ply-device-manager.c, fb_device_has_drm_device): a DRM framebuffer's
# device has a DRM card.
cn=$tmp/cn
cn_paint() { # cn_paint drm|firmware|none: console-night on a stand-in fb0
    rm -rf -- "$cn"
    mkdir -p "$cn/sys/class/graphics/fb0" "$cn/devices/pci0000:00/0000:00:02.0" "$cn/devices/platform/efi-framebuffer.0"
    printf '32\n' >"$cn/sys/class/graphics/fb0/bits_per_pixel"
    printf '640,400\n' >"$cn/sys/class/graphics/fb0/virtual_size"
    printf '2560\n' >"$cn/sys/class/graphics/fb0/stride"
    case $1 in
        drm)
            mkdir -p "$cn/devices/pci0000:00/0000:00:02.0/drm/card0" "$cn/devices/pci0000:00/0000:00:02.0/drm/renderD128"
            ln -s "$cn/devices/pci0000:00/0000:00:02.0" "$cn/sys/class/graphics/fb0/device"
            ;;
        firmware) ln -s "$cn/devices/platform/efi-framebuffer.0" "$cn/sys/class/graphics/fb0/device" ;;
    esac
    printf 'bird' >"$cn/fb0"
    SIMURVAN_SYS=$cn/sys SIMURVAN_FB=$cn/fb0 bash "$ROOT/system/usr/share/simurvan/bin/console-night"
}
cn_paint drm
# shellcheck disable=SC2016 # expanded by bash -c, not here
check "UI-15: a DRM driver's framebuffer is painted the night, whole" \
    bash -c 'test "$(stat -c %s "$1")" = $((2560 * 400)) && test "$(head -c 4 "$1" | od -An -tx1 | tr -d " \n")" = 241d1a0a' _ "$cn/fb0"
cn_paint firmware
check "UI-15: the firmware's framebuffer (efifb, vesafb: Plymouth's own screen) is left as Plymouth drew it" \
    test "$(cat "$cn/fb0")" = bird
cn_paint none
check "UI-15: a framebuffer with no device is left alone" test "$(cat "$cn/fb0")" = bird
check "the greeter rises out of Zafaran night" \
    grep -q 'background_color = "rgb(1a1d24)"' "$ROOT/system/usr/share/simurvan/greeter/hyprland.lua"

# --- Limine's menu, in the night it hands over to (ADR 0176) -------------------
# The menu Limine shows (a key held at start, or another system beside
# Simurvan) is the boot screen's night with the Simurgh above its entries:
# tests/limine_menu.py, from limine.rs's LOOK (the ISO's is the same,
# tests/iso_limine_test.sh) and the committed wallpaper.
MENU=$ROOT/tests/limine_menu.py
check "the menu's backdrop is the boot screen's night (#1A1D24)" python3 "$MENU" "$ROOT" night
check "the wallpaper is shown as drawn, on the night's own colour (term_background FF1A1D24)" python3 "$MENU" "$ROOT" veil
check "every edge pixel of the wallpaper is the backdrop: no edge at any screen size" python3 "$MENU" "$ROOT" border
check "the Simurgh and its halo stay clear of every line of the menu, 1280x720 to 4K" python3 "$MENU" "$ROOT" clear
check "every colour of the menu's text is at least 4.5:1 on the night (WCAG AA)" python3 "$MENU" "$ROOT" contrast
check "the wallpaper is drawn by make-boot-art.py from the Simurgh, and pinned" bash -c "
    grep -qF '  system/usr/share/simurvan/boot/limine.png' '$ROOT/packaging/art/boot-art.sha256' &&
    grep -q '^def limine_wallpaper(svg' '$ROOT/packaging/art/make-boot-art.py'"
refuse "the wallpaper no longer sets the name in Libron" grep -qE 'ImageFont\.truetype\(font_path, size\)|NAME = "SIMURVAN"' "$ROOT/packaging/art/make-boot-art.py"

# --- the ISO's loaders ---------------------------------------------------------
quiet="quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 $night"
check "the UEFI main entry: quiet, no cursor, the night" \
    grep -qF " $quiet " "$ROOT/iso/profile/efiboot/loader/entries/01-simurvan.conf"
check "the BIOS main entry: quiet, no cursor, the night" bash -c "
    awk '/^LABEL simurvan\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qF ' $quiet '"
check "iso/build.sh refuses an ISO whose main entries lack it" grep -qF "quiet_set='$quiet'" "$ROOT/iso/build.sh"
# The GPU driver's arrival under the Simurgh mode-sets nothing (ADR 0070):
# the main entries leave fbcon's take-over deferred; the speech entries
# bind it early as before.
refuse "the UEFI main entry binds fbcon early (fbcon=nodefer)" \
    grep -qw 'fbcon=nodefer' "$ROOT/iso/profile/efiboot/loader/entries/01-simurvan.conf"
refuse "the BIOS main entry binds fbcon early (fbcon=nodefer)" bash -c "
    awk '/^LABEL simurvan\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qw 'fbcon=nodefer'"
check "the speech entries bind it early" bash -c "
    grep -qw 'fbcon=nodefer' '$ROOT/iso/profile/efiboot/loader/entries/02-simurvan-speech.conf' &&
    awk '/^LABEL speech\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qw 'fbcon=nodefer'"
check "iso/build.sh refuses a main entry with it" grep -qF 'a main entry binds fbcon early' "$ROOT/iso/build.sh"
refuse "the speech entries keep their cursor and text" bash -c "
    cat '$ROOT'/iso/profile/efiboot/loader/entries/*.conf | grep accessibility=on | grep -qE 'quiet|cursor_default'"
refuse "no loader names Arch" grep -rniE 'arch ?linux' "$ROOT/iso/profile/efiboot" "$ROOT/iso/profile/syslinux" "$ROOT/iso/limine-iso.sh"
check "the live system paints the night when Plymouth quits" bash -c "
    grep -q 'bin/console-night' '$ROOT/iso/build.sh' &&
    grep -q 'plymouth-quit.service.d/simurvan-night.conf' '$ROOT/iso/build.sh'"
check "a shell after the installer gets its cursor back" grep -qF "printf '\\e[?25h'" "$ROOT/iso/profile/airootfs/root/.zlogin"

LI=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/live-identity
check "the live boot screen draws on the firmware's framebuffer at once, at any size (UseSimpledrm=2)" \
    grep -qF 'UseSimpledrm=2' "$LI"
refuse "not only above 1024x768 (UseSimpledrm=1 skips 640x480, 800x600, 1024x768)" grep -qF 'UseSimpledrm=1\n' "$LI"
check "in the screen's own pixels (DeviceScale=1)" grep -qF 'DeviceScale=1' "$LI"
check "iso/build.sh refuses a live initramfs without it" grep -qF "grep -qx 'UseSimpledrm=2'" "$ROOT/iso/build.sh"

# --- the Simurgh until the installer's first frame ------------------------------
ETC=$ROOT/iso/profile/airootfs/etc/systemd/system
BS=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/boot-screen
for u in plymouth-quit plymouth-quit-wait; do
    check "a splash boot skips $u.service (the installer quits Plymouth)" \
        grep -qx 'ConditionKernelCommandLine=!splash' "$ETC/$u.service.d/simurvan-installer.conf"
done
check "getty leaves tty1 to Plymouth (no reset, no hangup)" bash -c "
    grep -qx 'TTYReset=no' '$ETC/getty@tty1.service.d/autologin.conf' &&
    grep -qx 'TTYVHangup=no' '$ETC/getty@tty1.service.d/autologin.conf'"
check "the installer hands the screen over right before its first frame" bash -c "
    grep -q 'hand_over_boot_screen(&m);' '$ROOT/crates/simurvan-installer/src/tui.rs' &&
    grep -q '/usr/local/lib/simurvan/boot-screen' '$ROOT/crates/simurvan-installer/src/tui.rs'"
check "simurvan-install and the login shell hand it over every other way" bash -c "
    grep -q 'boot-screen handover' '$ROOT/iso/profile/airootfs/usr/local/bin/simurvan-install' &&
    grep -q 'boot-screen handover' '$ROOT/iso/profile/airootfs/root/.zlogin'"
check "the watch unit gives the console the screen if nothing does" \
    grep -qx 'ExecStart=/usr/local/lib/simurvan/boot-screen watch' "$ETC/simurvan-boot-screen.service"
check "iso/build.sh enables it" grep -qF 'multi-user.target.wants/simurvan-boot-screen.service' "$ROOT/iso/build.sh"
check "the live system's file permissions make it a program" \
    grep -qF '["/usr/local/lib/simurvan/boot-screen"]="0:0:755"' "$ROOT/iso/profile/profiledef.sh"
# LOGIN-BLACK: mkarchiso copies the profile's airootfs without its modes
# and gives a file another one only through profiledef.sh's
# file_permissions, so console-night, installed 755 by iso/build.sh but
# not listed there, was no program on the live ISO: the handover's night
# exited 126 unpainted (ISO E2E run 48456712687, all 27 boots), and text
# mode put the console's all-zero framebuffer on the screen until fbcon
# redrew it, a black frame between the Simurgh and the night. Every
# program iso/build.sh installs into the live root, and every one the
# handover runs, is a program there.
# shellcheck disable=SC2016 # iso/build.sh's own text
live_programs=$(sed -nE 's#^install [^"]*-D?m755 [^"]*"[^"]*" "\$P/airootfs(/[^"]+)"$#\1#p' "$ROOT/iso/build.sh")
for f in $live_programs \
    $(sed -nE 's#^(NIGHT|TEXT|FONT)=\$\{SIMURVAN_[A-Z]+:-(/[^}]+)\}$#\2#p' "$BS"); do
    check "the live system's file permissions make $f a program" grep -qF "[\"$f\"]=\"0:0:755\"" "$ROOT/iso/profile/profiledef.sh"
done
check "the live root's programs and the handover's are all checked above" \
    test "$(wc -l <<<"$live_programs")" -ge 3

# boot-screen handover with stand-ins, and a stand-in kernel that keeps what
# the screen shows (screen: one line per change): Plymouth's frame, the
# console's framebuffer (all zero until console-night paints it), or
# nothing when the CRTC is off; and what debugfs says each plane shows
# (dri/card0/state: who made the framebuffer on it).
#
# The stand-in Plymouth is the live ISO's: Arch's own, upstream's (the live
# root installs `plymouth` from the snapshot; Simurvan's CLOSEFB build is the
# installed system's only). deactivate drops DRM master and leaves its frame
# on the screen. Its plain quit, active, drops master and puts tty1 in text
# mode (fbcon, if bound, puts its framebuffer on the screen,
# FB_ACTIVATE_KD_TEXT). Every quit, --retain-splash too, then removes its
# framebuffers (drmModeRmFB, drm_fb_release at its exit), which turns the
# screen off if one is still the one shown (drm_framebuffer_remove); then
# the kernel puts the console's back (lastclose). The console's
# framebuffer set again through /dev/fb0 (console-text's FB) goes on the
# screen whenever no DRM master holds it, fbcon bound or not. The handover
# must show the Simurgh, then the night, and never black, however late
# fbcon binds: PR #170's ISO E2E runs caught the black frame of a retaining
# quit at all three sizes, run 48310501062 that of a plain quit at 1920x1080.
bs=$tmp/bs
mkdir -p "$bs/sys/class/vtconsole/vtcon0" "$bs/sys/class/vtconsole/vtcon1" "$bs/bin" "$bs/dri/card0"
echo '(S) dummy device' >"$bs/sys/class/vtconsole/vtcon0/name"
echo 1 >"$bs/sys/class/vtconsole/vtcon0/bind"
echo '(M) frame buffer device' >"$bs/sys/class/vtconsole/vtcon1/name"
cat >"$bs/kernel" <<'SH'
# Sourced by the stand-ins; $K is the stand-in machine's directory.
bound() { [[ $(cat "$K/sys/class/vtconsole/vtcon1/bind") == 1 ]]; }
shows() {
    case $(cat "$K/scanout") in
        plymouth) echo simurgh ;;
        off) echo black ;;
        fbdev) case $(cat "$K/fbdev") in night) echo night ;; simurgh) echo simurgh ;; *) echo black ;; esac ;;
    esac
}
seen() { local now; now=$(shows); [[ $(tail -n1 "$K/screen" 2>/dev/null) == "$now" ]] || echo "$now" >>"$K/screen"; }
scanout() {
    echo "$1" >"$K/scanout"
    case $1 in
        plymouth) printf 'plane[31]: plane-0\n\tfb=42\n\t\tallocated by = plymouthd\n' ;;
        fbdev) printf 'plane[31]: plane-0\n\tfb=7\n\t\tallocated by = [fbcon]\n' ;;
        off) printf 'plane[31]: plane-0\n\tfb=0\n' ;;
    esac >"$K/dri/card0/state"
    seen
}
SH
# shellcheck disable=SC2016 # expanded by the stand-ins, not here
{
    printf '#!/bin/bash\nK=%q\n. "$K/kernel"\n' "$bs"
    cat <<'SH'
case $1 in
    --ping) [[ ! -e $K/quit ]] ;;
    deactivate)
        echo "deactivate $(cat "$K/sys/class/vtconsole/vtcon1/bind")" >>"$K/log"
        # With $K/fbdisplay Plymouth holds /dev/fb0 as a second display
        # and draws the Simurgh over whatever was painted there until it
        # stops (/dev/fb0 read back the Simurgh in 3 of 54 boots, ISO E2E
        # runs 48449504432 and 48456712687): its last frame is what it
        # holds now.
        [[ -e $K/fbdisplay && -e $K/master ]] && echo simurgh >"$K/fbdev"
        rm -f -- "$K/master" ;;
    quit)
        mode=plain
        [[ ${2:-} == --retain-splash ]] && mode=retain
        echo "quit $(cat "$K/sys/class/vtconsole/vtcon1/bind") $mode $(shows)" >>"$K/log"
        if [[ $mode == plain && -e $K/master ]]; then
            echo text >"$K/kd"
            bound && scanout fbdev
        fi
        rm -f -- "$K/master"
        [[ $(cat "$K/scanout") == plymouth ]] && scanout off
        touch "$K/quit"
        scanout fbdev ;;
esac
SH
} >"$bs/bin/plymouth"
# shellcheck disable=SC2016 # expanded by the stand-ins, not here
printf '#!/bin/bash\nK=%q\n. "$K/kernel"\necho night >>"$K/log"\necho night >"$K/fbdev"\nseen\n' "$bs" >"$bs/bin/night"
# console-text: text mode (a bound fbcon's framebuffer forced on the
# screen), then, given FB, the console's framebuffer set again (on the
# screen when no DRM master holds it). With $K/slow the kernel's swap comes
# a little after the stand-in returns.
# shellcheck disable=SC2016 # expanded by the stand-ins, not here
{
    printf '#!/bin/bash\nK=%q\n. "$K/kernel"\n' "$bs"
    cat <<'SH'
echo "text $1${2:+ fb}" >>"$K/log"
echo text >"$K/kd"
swap() {
    if bound || [[ -n ${2:-} && ! -e $K/master ]]; then scanout fbdev; fi
}
if [[ -e $K/slow ]]; then
    d=$(cat "$K/slow"); d=${d:-0.1}
    (sleep "$d"; swap "$@") >/dev/null 2>&1 &
else
    swap "$@"
fi
exit 0
SH
} >"$bs/bin/text"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/bash\necho "font $(cat %s/sys/class/vtconsole/vtcon1/bind) utf8=${SYSTEMD_UTF8:-unset}" >>%s/log\n' "$bs" "$bs" >"$bs/bin/font"
chmod +x "$bs/bin/plymouth" "$bs/bin/night" "$bs/bin/text" "$bs/bin/font"
boot() {
    rm -f -- "$bs/log" "$bs/quit" "$bs/screen" "$bs/slow" "$bs/fbdisplay"
    echo 0 >"$bs/sys/class/vtconsole/vtcon1/bind"
    echo zero >"$bs/fbdev"
    echo graphics >"$bs/kd"
    touch "$bs/master"
    # shellcheck disable=SC2016 # the stand-in kernel's own variables
    K=$bs bash -c '. "$K/kernel" && scanout plymouth'
    : >"$bs/tty"
}
# The kernel binds fbcon at the first text written to the console, and a
# space in the current colours is no text to it (dummycon_putcs ignores
# erases): only what is left once plain spaces and line controls are taken
# out binds it.
cat >"$bs/binder" <<'SH'
#!/bin/bash
for _ in $(seq 150); do
    if [[ -n $(tr -d ' \r\n' <"$1/tty") ]]; then echo 1 >"$1/sys/class/vtconsole/vtcon1/bind"; exit 0; fi
    sleep 0.02
done
SH
bs_env=(LC_ALL=C SIMURVAN_PLYMOUTH="$bs/bin/plymouth" SIMURVAN_NIGHT="$bs/bin/night" SIMURVAN_TEXT="$bs/bin/text"
    SIMURVAN_FONT="$bs/bin/font" SIMURVAN_SYS="$bs/sys" SIMURVAN_TTY="$bs/tty" SIMURVAN_FB="$bs/fb" SIMURVAN_DRI="$bs/dri")
boot
bash "$bs/binder" "$bs" &
binder=$!
check "boot-screen handover runs" env "${bs_env[@]}" bash "$BS" handover
wait "$binder"
check "the console bound, Plymouth deactivated, night, text mode and the console's framebuffer, Plymouth quit off the screen, then the font in UTF-8" \
    test "$(paste -sd, "$bs/log")" = "deactivate 1,night,text $bs/tty fb,quit 1 retain night,font 1 utf8=1"
check "the screen goes from the Simurgh to the night, never black" test "$(paste -sd, "$bs/screen")" = 'simurgh,night'
check "and tty1 is in text mode for the installer" test "$(cat "$bs/kd")" = text
rm -f -- "$bs/log"
check "a second handover only sets the font" env "${bs_env[@]}" bash "$BS" handover
check "and quits nothing" test "$(paste -sd, "$bs/log")" = 'font 1 utf8=1'
# Plymouth can hold /dev/fb0 as a second display of its own and draws over
# it until it is deactivated (/dev/fb0 read back the Simurgh in 3 of 54
# boots, ISO E2E runs 48449504432 and 48456712687): the night is painted
# once Plymouth draws no more, before text mode shows that framebuffer.
boot
touch "$bs/fbdisplay"
bash "$bs/binder" "$bs" &
binder=$!
check "a handover where Plymouth draws into the console's framebuffer runs" env "${bs_env[@]}" bash "$BS" handover
wait "$binder"
check "the night is painted after Plymouth is deactivated and before text mode" \
    test "$(grep -E '^(deactivate|night|text)' "$bs/log" | paste -sd,)" = "deactivate 1,night,text $bs/tty fb"
check "so the screen goes from the Simurgh to the night, never black" test "$(paste -sd, "$bs/screen")" = 'simurgh,night'
# The race of run 48310501062, at its worst: fbcon not bound when Plymouth
# lets go (the bind's wait runs out). The order may not depend on it.
boot
check "a handover with fbcon never bound runs" env "${bs_env[@]}" bash "$BS" handover
check "Plymouth was deactivated and quit off the screen all the same" \
    test "$(grep -E '^(deactivate|quit)' "$bs/log" | paste -sd,)" = 'deactivate 0,quit 0 retain night'
check "and the screen still went from the Simurgh to the night, never black" test "$(paste -sd, "$bs/screen")" = 'simurgh,night'
# The kernel's swap a little late: the quit waits for it (debugfs), never
# a fixed sleep, and only as long as it takes.
boot
echo 1 >"$bs/sys/class/vtconsole/vtcon1/bind"
touch "$bs/slow"
check "a handover whose swap comes late runs" env "${bs_env[@]}" bash "$BS" handover
check "Plymouth is quit only once its frame is off the screen" grep -qx 'quit 1 retain night' "$bs/log"
check "and the screen went from the Simurgh to the night, never black" test "$(paste -sd, "$bs/screen")" = 'simurgh,night'
# Every wait in the handover is bounded by the clock: a count of rounds is
# a bound whose length is whatever a fork and a sleep cost on the machine.
refuse "no wait in boot-screen bounded by a count of rounds" grep -nE 'for \(\([a-z]+ = 0; [a-z]+ < [0-9]+' "$BS"
# The same late swap where a round of the wait costs next to nothing (a
# sleep that returns at once, as a fast runner's nearly did: Shell job
# 148719104092): the wait is bounded by the clock (0.25 s), not by a count
# of rounds, so a swap 0.1 s late (margin for loaded runners) is still waited for.
mkdir -p "$bs/fastbin"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/bash\ncase $1 in 0.0*) exit 0 ;; esac\nexec %q "$@"\n' "$(command -v sleep)" >"$bs/fastbin/sleep"
chmod +x "$bs/fastbin/sleep"
boot
echo 1 >"$bs/sys/class/vtconsole/vtcon1/bind"
echo 0.1 >"$bs/slow"
check "a handover whose swap comes 0.1 s late, with rounds that cost nothing, runs" \
    env "${bs_env[@]}" PATH="$bs/fastbin:$PATH" bash "$BS" handover
check "Plymouth is still quit only once its frame is off the screen" grep -qx 'quit 1 retain night' "$bs/log"
check "and the screen still went from the Simurgh to the night, never black" test "$(paste -sd, "$bs/screen")" = 'simurgh,night'
# The stand-in kernel holds to what the real one does, so the tests above
# mean what they say: Plymouth's plain quit (the handover's old one) with
# fbcon not yet bound is a black screen until the console's framebuffer
# is put back; the night must be painted before it shows.
boot
env "${bs_env[@]}" bash -c "\"\$SIMURVAN_NIGHT\"; \"\$SIMURVAN_PLYMOUTH\" quit" >/dev/null 2>&1
check "a plain quit before fbcon is bound turns the screen off (drm_framebuffer_remove)" \
    test "$(paste -sd, "$bs/screen")" = 'simurgh,black,night'
boot
env "${bs_env[@]}" bash -c "\"\$SIMURVAN_PLYMOUTH\" quit --retain-splash" >/dev/null 2>&1
check "an unpainted console framebuffer is black (console-night first)" \
    test "$(paste -sd, "$bs/screen")" = 'simurgh,black'
# PR #170's first handover (night, console bound, quit retaining, then text
# mode) with the live ISO's Plymouth, as its ISO E2E runs saw it: the
# retaining quit removes the framebuffer on the screen all the same.
boot
echo 1 >"$bs/sys/class/vtconsole/vtcon1/bind"
env "${bs_env[@]}" bash -c "\"\$SIMURVAN_NIGHT\"; \"\$SIMURVAN_PLYMOUTH\" quit --retain-splash; \"\$SIMURVAN_TEXT\" \"\$SIMURVAN_TTY\"" >/dev/null 2>&1
check "the live ISO's Plymouth quit retaining with its frame on the screen is a black frame" \
    test "$(paste -sd, "$bs/screen")" = 'simurgh,black,night'
# A plain space binds nothing (the handover's old write): the stand-in
# kernel holds to that, so the test above means what it says.
: >"$bs/tty2"
printf ' \r' >"$bs/tty2"
check "a plain space is no text to the console (dummycon ignores erases)" test -z "$(tr -d ' \r\n' <"$bs/tty2")"
boot
echo 1 >"$bs/sys/class/vtconsole/vtcon1/bind"
check "boot-screen watch hands over when nothing has within its limit" \
    env "${bs_env[@]}" SIMURVAN_BOOT_SCREEN_LIMIT=0 bash "$BS" watch
check "the watch's handover quit Plymouth off the screen" grep -qx 'quit 1 retain night' "$bs/log"
check "and deactivated it first, then painted the night" test "$(sed -n 1,2p "$bs/log" | paste -sd,)" = 'deactivate 1,night'
# shellcheck disable=SC2016 # the script's own text
check "the handover never quits Plymouth plainly" \
    test "$(grep -E '"\$PLYMOUTH" quit' "$BS" | grep -vc -- 'quit --retain-splash')" = 0
# shellcheck disable=SC2016 # the script's own text, read by Python
check "the handover deactivates Plymouth, paints the night, and gives the console the screen before it quits" python3 -c '
import sys
h = open(sys.argv[1]).read().split("handover() {", 1)[1]
d, n, t, q = (h.index(w) for w in ("\"$PLYMOUTH\" deactivate", "\"$NIGHT\"", "\"$TEXT\" \"$TTY\" \"$FBDEV\"", "\"$PLYMOUTH\" quit"))
sys.exit(0 if d < n < t < q else 1)
' "$BS"
check "the handover waits for the screen without a fixed sleep longer than a frame" bash -c "
    ! sed -n '/^handover() {/,/^}/p' '$BS' | grep -nE '^[[:space:]]*sleep (0\.[1-9]|[1-9])'"

# console-text on a pseudo-terminal left raw, as a retaining Plymouth leaves
# tty1: canonical again, echo on (the VT-only steps fail on a pty and are
# skipped); a missing console is no error.
CT=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/console-text
check "console-text is a program on the live system" bash -c "
    test -x '$CT' && grep -qF '[\"/usr/local/lib/simurvan/console-text\"]=\"0:0:755\"' '$ROOT/iso/profile/profiledef.sh'"
check "console-text makes a raw terminal canonical with echo" python3 - "$CT" <<'PY'
import os, pty, subprocess, sys, termios, tty
master, slave = pty.openpty()
tty.setraw(slave)
assert not termios.tcgetattr(slave)[3] & termios.ICANON
subprocess.run([sys.argv[1], os.ttyname(slave)], check=True, timeout=20)
a = termios.tcgetattr(slave)
sys.exit(0 if a[3] & termios.ICANON and a[3] & termios.ECHO and a[3] & termios.ISIG and a[0] & termios.ICRNL else 1)
PY
check "console-text leaves canonical settings as they are" python3 - "$CT" <<'PY'
import os, pty, subprocess, sys, termios
master, slave = pty.openpty()
a = termios.tcgetattr(slave)
a[3] &= ~termios.ECHO
termios.tcsetattr(slave, termios.TCSANOW, a)
subprocess.run([sys.argv[1], os.ttyname(slave)], check=True, timeout=20)
sys.exit(0 if not termios.tcgetattr(slave)[3] & termios.ECHO else 1)
PY
check "console-text never fails, even without a console" "$CT" "$tmp/no-such-tty"
check "console-text never fails, even without a framebuffer" "$CT" "$tmp/no-such-tty" "$tmp/no-such-fb"
check "console-text sets the console's framebuffer again with FB_ACTIVATE_FORCE" bash -c "
    grep -q 'FBIOPUT_VSCREENINFO = 0x4601' '$CT' && grep -q 'FB_ACTIVATE_FORCE = 128' '$CT' && grep -q 'FB_ACTIVATE_OFFSET = 84' '$CT'"
check "iso/build.sh refuses a live system that quits the Simurgh plainly or lacks console-text" bash -c "
    grep -qF \"grep -q 'quit --retain-splash'\" '$ROOT/iso/build.sh' && grep -qF 'no plymouth deactivate first' '$ROOT/iso/build.sh' && grep -qF \"grep -q 'FBIOPUT_VSCREENINFO'\" '$ROOT/iso/build.sh' && grep -qF 'usr/local/lib/simurvan/console-text' '$ROOT/iso/build.sh' &&
    grep -qE '^for pkg in .* python; do' '$ROOT/iso/build.sh'"

# --- no Arch on the live system --------------------------------------------------
refuse "the live banner has no kernel release (…-arch1-1)" grep -qF '\\r' "$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/live-identity"
refuse "Arch's Installation_guide is not listed" grep -q Installation_guide "$ROOT/iso/profile/profiledef.sh"
check "and is removed from releng's tree" grep -qF "rm -f -- \"\$P/airootfs/usr/local/bin/Installation_guide\"" "$ROOT/iso/build.sh"

# --- Plymouth's own themes -------------------------------------------------------
PB=$ROOT/packaging/plymouth/PKGBUILD
refuse "Plymouth is built without Arch's logo" grep -n 'archlinux-logo' "$PB"
check "its built-in logo is the Simurgh the theme installs" bash -c "
    grep -q -- '-D logo=/usr/share/plymouth/themes/simurvan/simurgh.png' '$PB' && test -f '$PLY/simurgh.png'"
refuse "the spinner theme gets no Arch watermark" grep -n 'watermark\.png' "$PB"

# --- the installed system's name -------------------------------------------------
ID=$ROOT/system/usr/share/simurvan/bin/identity
HOOK=$ROOT/system/usr/share/libalpm/hooks/40-simurvan-identity.hook
fake=$tmp/root
mkdir -p "$fake/etc" "$fake/usr/lib"
printf 'NAME="Arch Linux"\nPRETTY_NAME="Arch Linux"\nID=arch\nLOGO=archlinux-logo\n' >"$fake/usr/lib/os-release"
ln -s ../usr/lib/os-release "$fake/etc/os-release"
printf 'Arch Linux \\r (\\l)\n\n' >"$fake/etc/issue"
check "identity runs on a filesystem package's /etc" bash "$ID" "$fake"
check "os-release says Simurvan, Arch-based" bash -c "
    grep -qx 'PRETTY_NAME=\"Simurvan\"' '$fake/etc/os-release' &&
    grep -qx 'ID=simurvan' '$fake/etc/os-release' && grep -qx 'ID_LIKE=arch' '$fake/etc/os-release'"
refuse "os-release names no Arch logo or name" grep -qiE 'arch ?linux|LOGO=' "$fake/etc/os-release"
check "the package's own file is left to pacman" grep -qx 'ID=arch' "$fake/usr/lib/os-release"
check "the console banner is Simurvan, without the kernel release" test "$(head -n1 "$fake/etc/issue")" = 'Simurvan (\l)'
check "the hook runs it after filesystem and simurvan change" bash -c "
    grep -qx 'Target = usr/lib/os-release' '$HOOK' && grep -qx 'Target = usr/share/simurvan/bin/identity' '$HOOK' &&
    grep -qx 'Operation = Install' '$HOOK' && grep -qx 'Operation = Upgrade' '$HOOK' &&
    grep -qx 'When = PostTransaction' '$HOOK' && grep -qx 'Exec = /usr/share/simurvan/bin/identity' '$HOOK'"
check "before mkinitcpio's hook copies os-release into the initramfs" \
    test "$(printf '%s\n' "${HOOK##*/}" 90-mkinitcpio-install.hook | LC_ALL=C sort | head -n1)" = "${HOOK##*/}"
check "the installer's preflight resumes on a system so named" grep -q 'id == simurvan' "$ROOT/installer/lib/preflight.sh"

# --- the login's root units, sandboxed (audit UI-12) ------------------------------
# Defence in depth for the root units around the login screen: each is
# allowed what its program does and nothing more (systemd.exec(5)).
U=$ROOT/system/usr/lib/systemd/system
key() { grep -qx -- "$2" "$U/$1"; } # key UNIT LINE: the line is in the unit, whole
# The prewarm reads world-readable files under /usr into the page cache:
# no root, no writes, no network.
for line in DynamicUser=yes ProtectSystem=strict ProtectHome=yes PrivateNetwork=yes NoNewPrivileges=yes; do
    check "UI-12 prewarm: $line" key simurvan-login-prewarm.service "$line"
done
# The watch reads the greeter's record (untrusted, ADR 0055) and writes
# only root's own directory; systemctl and loginctl reach systemd and
# logind over their sockets in /run, which a read-only /run still serves.
for line in ProtectSystem=strict ProtectHome=yes PrivateNetwork=yes NoNewPrivileges=yes \
    RuntimeDirectory=simurvan/login-root RuntimeDirectoryPreserve=yes; do
    check "UI-12 watch: $line" key simurvan-login-watch.service "$line"
done
# Root's directory stays as ADR 0055 has it (gpu-guest.sh: root 755), and
# outlives the watch: the text login and the display fallback read it.
check "UI-12 watch: root's directory is 0755" key simurvan-login-watch.service RuntimeDirectoryMode=0755
refuse "UI-12 watch: never the greeter's directory writable" grep -qE '^ReadWritePaths=.*/run/simurvan/login(/| |$)' "$U/simurvan-login-watch.service"
# The hold opens DRM cards and nothing else, writes nothing.
for line in 'DeviceAllow=char-drm rw' ProtectSystem=strict ProtectHome=yes NoNewPrivileges=yes RestrictAddressFamilies=AF_UNIX; do
    check "UI-12 hold: $line" key simurvan-splash-hold.service "$line"
done
# Its condition, `plymouth --ping`, talks to plymouthd over an abstract
# socket (ply-boot-protocol.h, "/org/freedesktop/plymouthd"), and abstract
# sockets belong to a network namespace: PrivateNetwork=yes would fail the
# ping, skip the hold and lose the boot screen's frame. AF_UNIX only keeps
# the hold off every network without that.
refuse "UI-12 hold: no private network (Plymouth's socket is abstract)" grep -q '^PrivateNetwork=' "$U/simurvan-splash-hold.service"
# ADR 0181: the login's hold opens DRM cards and writes only the console's
# bind switches (/sys, which ProtectSystem=strict leaves writable): no
# network at all, no homes, the rest read-only.
for line in 'DeviceAllow=char-drm rw' ProtectSystem=strict ProtectHome=yes NoNewPrivileges=yes PrivateNetwork=yes RestrictAddressFamilies=AF_UNIX; do
    check "UI-12 login hold: $line" key simurvan-login-hold@.service "$line"
done
refuse "UI-12 login hold: /sys stays writable for the console's bind switch" grep -qE '^ProtectKernelTunables=yes' "$U/simurvan-login-hold@.service"
if command -v systemd-analyze >/dev/null 2>&1; then
    for u in simurvan-login-prewarm simurvan-login-watch simurvan-splash-hold simurvan-machine; do
        # Every key known and every value read: systemd-analyze names a
        # line of the file (FILE:LINE: ...) for anything it ignores. The
        # rest of what it says (programs and units of the real system
        # missing here) differs between systemd versions and is no test.
        ignored=$(cd "$U" && systemd-analyze verify --man=no --generators=no "$u.service" 2>&1 | grep -E "$u\.service:[0-9]+: ")
        refuse "UI-12: $u.service: every line read (systemd-analyze verify)" test -n "$ignored"
        [[ -z $ignored ]] || printf '%s\n' "$ignored"
    done
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
