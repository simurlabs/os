#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the stand-ins
# ADR 0326: the lock screen's fingerprint. lock-fingerprint with stand-ins
# for fc-list, fprintd-list and id: the glyph only when a finger is set and
# the font is there, nothing otherwise, never slow, always exit 0. Then the
# skel lock screen (the glyph inside the field, the reader's line under the
# card, Caps Lock under that, hyprlock's own reason on a failure), the
# font (read with the standard library: the glyph at U+E000, drawn from the
# shell's own icon), and where it ships.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}

PROG=$ROOT/system/usr/share/simurvan/bin/lock-fingerprint
SKEL=$ROOT/system/usr/share/simurvan/skel/hypr/hyprlock.conf
FONT=$ROOT/system/usr/share/simurvan/fonts/simurvan-symbols.ttf
GLYPH=$'\xee\x80\x80'

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
# Stand-ins, steered by files in $work: fc-list finds the font unless
# no-font exists; fprintd-list prints list.txt and exits with list.rc,
# after sleeping list.sleep seconds; each call is logged.
cat >"$bin/fc-list" <<EOF
#!/usr/bin/env bash
echo "fc-list \$*" >>"$work/calls"
[[ ! -e $work/no-font ]]
EOF
cat >"$bin/fprintd-list" <<EOF
#!/usr/bin/env bash
echo "fprintd-list \$*" >>"$work/calls"
[[ -e $work/list.sleep ]] && sleep "\$(cat "$work/list.sleep")"
cat "$work/list.txt" 2>/dev/null
exit "\$(cat "$work/list.rc" 2>/dev/null || echo 0)"
EOF
cat >"$bin/id" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -un ]] && echo fromid
EOF
chmod +x "$bin"/*

# run [VAR=value...]: lock-fingerprint with the stand-ins; its output in
# $out, its exit code in $rc, how long it took (tenths) in $took.
run() {
    rm -f -- "$work/calls"
    local t0 t1
    t0=$(date +%s%N)
    out=$(env PATH="$bin:$PATH" USER=saman SIMURVAN_FPRINT_WAIT=1 "$@" bash "$PROG")
    rc=$?
    t1=$(date +%s%N)
    took=$(((t1 - t0) / 100000000))
}
reset() { rm -f -- "$work/no-font" "$work/list.txt" "$work/list.rc" "$work/list.sleep" "$work/calls"; }
set_list() { printf '%s\n' "$@" >"$work/list.txt"; }
ENROLLED=("Using device /net/reactivated/Fprint/Device/0" "Fingerprints for user saman on Goodix MOC Fingerprint Sensor (press):" " - #0: right-index-finger")

reset
set_list "${ENROLLED[@]}"
run
check "a finger set: the glyph, U+E000, and nothing else" test "$out" = "$GLYPH"
check "... exit 0" test "$rc" -eq 0
check "... asked for this person" grep -qx 'fprintd-list saman' "$work/calls"
set_list "${ENROLLED[@]}" " - #1: left-index-finger"
run
check "two fingers set: one glyph" test "$out" = "$GLYPH"

set_list "Using device /net/reactivated/Fprint/Device/0" "User saman has no fingers enrolled for Goodix MOC Fingerprint Sensor."
run
check "no finger set: nothing" test -z "$out"
check "... exit 0" test "$rc" -eq 0

set_list "No devices available"
echo 1 >"$work/list.rc"
run
check "no reader (fprintd-list fails): nothing, exit 0" bash -c '[[ -z $1 && $2 == 0 ]]' _ "$out" "$rc"

reset
set_list "Fingerprints for user saman:" " - #0: right-index-finger"
echo 1 >"$work/list.rc"
run
check "a finger listed, even with fprintd-list failing after: the glyph" test "$out" = "$GLYPH"

reset
set_list "Fingerprints for user saman: - #0: right-index-finger is what you would see" "#0: right-index-finger"
run
check "only a line naming a set finger counts (not words around one)" test -z "$out"

reset
set_list "${ENROLLED[@]}"
touch "$work/no-font"
run
check "the font missing: nothing (never a box in the field)" test -z "$out"
check "... and fprintd is not asked" bash -c '! grep -q fprintd-list "$1"' _ "$work/calls"
check "... the font asked for by its family" grep -qx 'fc-list -q Simurvan Symbols' "$work/calls"

reset
set_list "${ENROLLED[@]}"
echo 10 >"$work/list.sleep"
run
check "a reader that does not answer: nothing, within the wait" bash -c '[[ -z $1 && $2 == 0 && $3 -lt 30 ]]' _ "$out" "$rc" "$took"

reset
set_list "${ENROLLED[@]}"
run USER=
check "USER unset: the account's name from id" grep -qx 'fprintd-list fromid' "$work/calls"

rm -f -- "$bin/fprintd-list"
reset
run PATH="$bin:/usr/bin:/bin"
check "no fprintd at all: nothing, exit 0" bash -c '[[ -z $1 && $2 == 0 ]]' _ "$out" "$rc"

# The skel lock screen.
block() { # block FILE TEXT: the block (from its header to its closing brace) holding TEXT
    awk -v want="$2" '/^[a-z-]+ \{/ { b = ""; inb = 1 } inb { b = b $0 "\n" } /^\}/ { if (inb && index(b, want)) printf "%s", b; inb = 0 }' "$1"
}
glyph=$(block "$SKEL" 'lock-fingerprint')
check "lock: the glyph is a label run once from lock-fingerprint" grep -qx '    text = cmd\[update:0\] /usr/share/simurvan/bin/lock-fingerprint' <<<"$glyph"
check "... in Simurvan Symbols, in the theme's colour" bash -c 'grep -qx "    font_family = Simurvan Symbols" <<<"$1" && grep -qx "    color = \$simurvan_subtext" <<<"$1"' _ "$glyph"
field=$(block "$SKEL" 'placeholder_text')
# Inside the field: on its row, its centre at least half a glyph inside the
# right end, over the field (a higher zindex).
inside() {
    python3 - "$1" "$2" <<'PY'
import re, sys
glyph, field = sys.argv[1], sys.argv[2]
def val(b, k):
    m = re.search(r"^\s*%s = (.+)$" % re.escape(k), b, re.M)
    return m.group(1).strip()
gx, gy = [int(v) for v in val(glyph, "position").split(",")]
fx, fy = [int(v) for v in val(field, "position").split(",")]
fw, fh = [int(v) for v in val(field, "size").split(",")]
size = int(val(glyph, "font_size")) * 4 // 3   # points to pixels, about
ok = gy == fy and gx + size // 2 + 8 <= fx + fw // 2 and gx >= fx + fw // 4
ok = ok and int(val(glyph, "zindex")) > int(val(field, "zindex"))
sys.exit(0 if ok else 1)
PY
}
check "... inside the field's right end, over it" inside "$glyph" "$field"
prompt=$(block "$SKEL" '$FPRINTPROMPT')
check "lock: the reader's own line under the card" bash -c '[[ -n $1 ]] && grep -qx "    text = \$FPRINTPROMPT" <<<"$1"' _ "$prompt"
caps=$(block "$SKEL" 'Caps Lock is on')
ypos() { sed -n 's/^    position = [-0-9]*, \(-\?[0-9]*\)$/\1/p' <<<"$1"; }
foot=$(block "$SKEL" '$LAYOUT')
check "... below the keyboard's foot, and Caps Lock below it (both can show)" \
    bash -c '(( $1 < $2 && $3 < $1 ))' _ "$(ypos "$prompt")" "$(ypos "$foot")" "$(ypos "$caps")"
check "a failure says hyprlock's reason, in the danger colour (a finger or a password)" \
    grep -qx '    fail_text = <span foreground="\$simurvan_danger_hex">\$FAIL</span>' <<<"$field"
check "... and the field's edge turns the danger colour, as before" grep -qx '    fail_color = \$simurvan_danger' <<<"$field"
check "lock: Simurvan Symbols draws the glyph alone" test "$(grep -c 'font_family = Simurvan Symbols' "$SKEL")" -eq 1

# The font, read with the standard library.
font_checks() {
    python3 - "$FONT" "$ROOT/shell/components/Icons.js" <<'PY'
import hashlib, re, struct, sys
data = open(sys.argv[1], "rb").read()
icons = open(sys.argv[2], encoding="utf-8").read()
fails = []
def ok(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
n = struct.unpack(">H", data[4:6])[0]
tables = {}
for i in range(n):
    tag, _, off, length = struct.unpack(">4sIII", data[12 + 16 * i:28 + 16 * i])
    tables[tag.decode()] = (off, length)
ok("font: a TrueType font with its tables", data[:4] == b"\x00\x01\x00\x00" and all(t in tables for t in ["cmap", "glyf", "loca", "head", "name", "hmtx"]))
# cmap: the glyph for U+E000 (format 4).
off = tables["cmap"][0]
_, count = struct.unpack(">HH", data[off:off + 4])
gid = 0
for i in range(count):
    pid, eid, sub = struct.unpack(">HHI", data[off + 4 + 8 * i:off + 12 + 8 * i])
    s = off + sub
    if struct.unpack(">H", data[s:s + 2])[0] != 4:
        continue
    seg2 = struct.unpack(">H", data[s + 6:s + 8])[0]
    ends = struct.unpack(">%dH" % (seg2 // 2), data[s + 14:s + 14 + seg2])
    starts = struct.unpack(">%dH" % (seg2 // 2), data[s + 16 + seg2:s + 16 + 2 * seg2])
    deltas = struct.unpack(">%dh" % (seg2 // 2), data[s + 16 + 2 * seg2:s + 16 + 3 * seg2])
    roff_at = s + 16 + 3 * seg2
    ranges = struct.unpack(">%dH" % (seg2 // 2), data[roff_at:roff_at + seg2])
    for k in range(seg2 // 2):
        if starts[k] <= 0xE000 <= ends[k]:
            if ranges[k] == 0:
                gid = (0xE000 + deltas[k]) & 0xFFFF
            else:
                at = roff_at + 2 * k + ranges[k] + 2 * (0xE000 - starts[k])
                gid = struct.unpack(">H", data[at:at + 2])[0]
ok("font: U+E000 has a glyph", gid > 0)
# glyf: that glyph has outlines (contours) and a box inside the em.
hoff = tables["head"][0]
upm = struct.unpack(">H", data[hoff + 18:hoff + 20])[0]
long_loca = struct.unpack(">h", data[hoff + 50:hoff + 52])[0] == 1
loff = tables["loca"][0]
if long_loca:
    a, b = struct.unpack(">II", data[loff + 4 * gid:loff + 4 * gid + 8])
else:
    a, b = [2 * x for x in struct.unpack(">HH", data[loff + 2 * gid:loff + 2 * gid + 4])]
g = tables["glyf"][0] + a
contours, xmin, ymin, xmax, ymax = struct.unpack(">hhhhh", data[g:g + 10]) if b > a else (0, 0, 0, 0, 0)
ok("font: the fingerprint is drawn (several outlines, as its strokes)", contours >= 5)
ok("font: within the em, centred like the icon", 0 <= xmin and xmax <= upm and abs((xmin + xmax) / 2 - upm / 2) < upm * 0.06)
# name: the family, and the version naming the icons it was drawn from.
noff = tables["name"][0]
_, cnt, soff = struct.unpack(">HHH", data[noff:noff + 6])
names = {}
for i in range(cnt):
    pid, eid, lid, nid, ln, o = struct.unpack(">HHHHHH", data[noff + 6 + 12 * i:noff + 18 + 12 * i])
    raw = data[noff + soff + o:noff + soff + o + ln]
    names[nid] = raw.decode("utf-16-be") if pid == 3 else raw.decode("latin-1")
ok("font: its family is Simurvan Symbols", names.get(1) == "Simurvan Symbols")
m = re.search(r'"fingerprint":\s*"([^"]+)"', icons)
want = hashlib.sha256(("fingerprint=%s\n" % m.group(1)).encode()).hexdigest() if m else "?"
ok("font: drawn from the shell's fingerprint icon as it is now (make-symbols-font.py again when it changes)", names.get(5, "").endswith("icons sha256:" + want))
PY
}
while read -r verdict name; do
    if [[ $verdict == PASS ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
done < <(font_checks)

check "font: shipped where fontconfig looks (stage.sh)" \
    grep -qF 'install -Dm644 -- "$f" "$DEST/usr/share/fonts/simurvan/${f##*/}"' "$ROOT/packaging/stage.sh"
check "the programs it runs come on the medium (ADR 0324)" \
    bash -c 'for p in fc-list fprintd-list timeout grep; do grep -qP "^$p\t" "$1" || exit 1; done' _ "$ROOT/packaging/programs.tsv"
check "the record is written and indexed" \
    bash -c 'test -f "$1/docs/adr/0326-the-lock-screen-reads-a-finger.md" && grep -qF "0326-the-lock-screen-reads-a-finger.md" "$1/docs/adr/README.md"' _ "$ROOT"
check "CI runs this test" grep -qF 'bash tests/lock_fingerprint_test.sh' "$ROOT/.github/workflows/ci.yml"

printf 'lock fingerprint: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
