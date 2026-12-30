#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the stand-ins
# ADR 0326: the lock screen's fingerprint. lock-fingerprint with stand-ins
# for fc-list, fprintd-list and id: the glyph only when a finger is set and
# the font is there, nothing otherwise, never slow, always exit 0. ADR
# 0379: refresh asks fprintd and keeps its answer; ready only reads that
# answer and never asks fprintd, so the lock screen never waits on it. Then the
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

# run [VAR=value...] -- ARGS: lock-fingerprint ARGS with the stand-ins;
# its output in $out, its exit code in $rc, how long it took (tenths) in
# $took.
run() {
    local vars=()
    while (($#)) && [[ $1 != -- ]]; do vars+=("$1"); shift; done
    shift
    rm -f -- "$work/calls"
    local t0 t1
    t0=$(date +%s%N)
    out=$(env PATH="$bin:$PATH" USER=saman SIMURVAN_FPRINT_WAIT=1 XDG_RUNTIME_DIR="$work/xdg" "${vars[@]}" bash "$PROG" "$@")
    rc=$?
    t1=$(date +%s%N)
    took=$(((t1 - t0) / 100000000))
}
reset() { rm -f -- "$work/no-font" "$work/list.txt" "$work/list.rc" "$work/list.sleep" "$work/calls" "$KEPT"; }
mkdir -p "$work/xdg"
KEPT=$work/xdg/simurvan/fingerprint
# ask [VAR=value...]: refresh (fprintd asked, its answer kept; its calls in
# $asked), then ready, which reads the answer kept: its exit code in $rc.
ask() {
    run "$@" -- refresh
    asked=$(cat -- "$work/calls" 2>/dev/null)
    run "$@" -- ready
}
set_list() { printf '%s\n' "$@" >"$work/list.txt"; }
ENROLLED=("Using device /net/reactivated/Fprint/Device/0" "Fingerprints for user saman on Goodix MOC Fingerprint Sensor (press):" " - #0: right-index-finger")

# ready after refresh: a finger set, asked of fprintd within the wait.
reset
set_list "${ENROLLED[@]}"
ask
check "ready: a finger set" test "$rc" -eq 0
check "... asked for this person" grep -qx 'fprintd-list saman' <<<"$asked"
check "... and says nothing" test -z "$out"
set_list "${ENROLLED[@]}" " - #1: left-index-finger"
ask
check "ready: two fingers set" test "$rc" -eq 0
set_list "Using device /net/reactivated/Fprint/Device/0" "User saman has no fingers enrolled for Goodix MOC Fingerprint Sensor."
ask
check "not ready: no finger set" test "$rc" -ne 0
set_list "No devices available"
echo 1 >"$work/list.rc"
ask
check "not ready: no reader (fprintd-list fails)" test "$rc" -ne 0
reset
set_list "Fingerprints for user saman:" " - #0: right-index-finger"
echo 1 >"$work/list.rc"
ask
check "ready: a finger listed, even with fprintd-list failing after" test "$rc" -eq 0
reset
set_list "Fingerprints for user saman: - #0: right-index-finger is what you would see" "#0: right-index-finger"
ask
check "not ready: only a line naming a set finger counts" test "$rc" -ne 0
reset
set_list "${ENROLLED[@]}"
echo 10 >"$work/list.sleep"
run -- refresh
check "refresh: a reader that does not answer, given up within the wait" bash -c '[[ $1 == 0 && $2 -lt 30 ]]' _ "$rc" "$took"
run -- ready
check "... not ready" test "$rc" -ne 0
reset
set_list "${ENROLLED[@]}"
ask USER=
check "ready: USER unset, the account's name from id" grep -qx 'fprintd-list fromid' <<<"$asked"
mv -- "$bin/fprintd-list" "$work/fprintd-list.off"
ask PATH="$bin:/usr/bin:/bin"
check "not ready: no fprintd at all" test "$rc" -ne 0
mv -- "$work/fprintd-list.off" "$bin/fprintd-list"

# ADR 0379: ready reads the answer kept and never asks fprintd.
reset
set_list "${ENROLLED[@]}"
run -- ready
check "ADR 0379: no answer kept yet: not ready, and fprintd never asked" bash -c '[[ $1 != 0 ]] && ! grep -q fprintd-list "$2" 2>/dev/null' _ "$rc" "$work/calls"
run -- refresh
check "refresh keeps yes for a finger set, exit 0" bash -c '[[ $1 == 0 && $(cat "$2") == yes ]]' _ "$rc" "$KEPT"
check "... in this person's own folder (0700), no temporary file left" bash -c '[[ $(stat -c %a "$1") == 700 ]] && ! ls "$1" | grep -q tmp' _ "$work/xdg/simurvan"
echo 10 >"$work/list.sleep"
run -- ready
check "ready with a reader that hangs: at once, from the answer kept" bash -c '[[ $1 == 0 && $2 -lt 5 ]] && ! grep -q fprintd-list "$3" 2>/dev/null' _ "$rc" "$took" "$work/calls"
rm -f -- "$work/list.sleep"
set_list "User saman has no fingers enrolled for Goodix MOC Fingerprint Sensor."
run -- refresh
check "refresh keeps no once the finger is taken away" grep -qx no "$KEPT"

run -- ready
check "... and ready says so" test "$rc" -ne 0

# CodeRabbit on #463: refreshes are one at a time, so an older answer
# never lands over a newer one. The older refresh reads "no finger", then
# its reader is slow; a newer one starts meanwhile, after the finger is
# set. Without the lock the older "no" was renamed in last.
bin2=$work/bin2
mkdir -p "$bin2"
cat >"$bin2/fprintd-list" <<EOF
#!/usr/bin/env bash
listed=\$(cat "$work/list.txt" 2>/dev/null)
if [[ -e $work/slow-once ]]; then rm -f -- "$work/slow-once"; : >"$work/older-read"; sleep 0.8; fi
printf '%s\\n' "\$listed"
EOF
chmod +x "$bin2/fprintd-list"
reset
set_list "Fingerprints for user saman on Goodix MOC Fingerprint Sensor (press):" "User saman has no fingers enrolled for Goodix MOC Fingerprint Sensor (press)."
rm -f -- "$work/older-read"
touch "$work/slow-once"
env PATH="$bin2:$bin:$PATH" USER=saman SIMURVAN_FPRINT_WAIT=1 XDG_RUNTIME_DIR="$work/xdg" bash "$PROG" refresh &
older=$!
# The finger is set only once the older reader has read "no finger"
# (CodeRabbit on #463): a fixed delay let a late reader read the new list.
for ((i = 0; i < 100; i++)); do [[ -e $work/older-read ]] && break; sleep 0.05; done
check "refresh: the older reader read the list before the finger was set" test -e "$work/older-read"
set_list "${ENROLLED[@]}"
env PATH="$bin2:$bin:$PATH" USER=saman SIMURVAN_FPRINT_WAIT=1 XDG_RUNTIME_DIR="$work/xdg" bash "$PROG" refresh
wait "$older"
check "refresh: a newer answer is never overwritten by an older, slower one" grep -qx yes "$KEPT"
check "refresh: the lock is a file of its own beside the answer" test -e "$work/xdg/simurvan/fingerprint.lock"
# CodeRabbit on #463: a wait in fractions of a second still refreshes.
reset
set_list "${ENROLLED[@]}"
env PATH="$bin:$PATH" USER=saman SIMURVAN_FPRINT_WAIT=0.2 XDG_RUNTIME_DIR="$work/xdg" bash "$PROG" refresh
check "refresh: SIMURVAN_FPRINT_WAIT=0.2 still keeps the answer" grep -qx yes "$KEPT"

# glyph: only on a lock screen that reads a finger, and with its font.
reset
run SIMURVAN_LOCK_FINGERPRINT=1 -- glyph
check "glyph: a lock screen reading a finger: U+E000, and nothing else" test "$out" = "$GLYPH"
check "... exit 0" test "$rc" -eq 0
check "... the font asked for by its family" grep -qx 'fc-list -q Simurvan Symbols' "$work/calls"
check "... and fprintd never asked (lock already did)" bash -c '! grep -q fprintd-list "$1"' _ "$work/calls"
run -- glyph
check "glyph: a lock screen not reading a finger: nothing" bash -c '[[ -z $1 && $2 == 0 ]]' _ "$out" "$rc"
touch "$work/no-font"
run SIMURVAN_LOCK_FINGERPRINT=1 -- glyph
check "glyph: the font missing: nothing (never a box in the field)" bash -c '[[ -z $1 && $2 == 0 ]]' _ "$out" "$rc"

# line: our words for each of hyprlock 0.9.7's (src/auth/Fingerprint.cpp).
line_is() { # line_is PROMPT FAIL WANT
    run -- line "$1" "$2"
    [[ $out == "$3" && $rc == 0 ]]
}
check "line: nothing before hyprlock reads (no finger, no reader)" line_is '' '' ''
check "line: waiting, our words as they are" line_is 'Type your password, or touch the reader' '' 'Type your password, or touch the reader'
check "line: reading" line_is 'Reading your finger' '' 'Reading your finger'
check "line: a finger not known, and reading again" line_is 'Could not match fingerprint. Try again.' 'Fingerprint did not match' 'Not recognised. Touch the reader again, or type your password'
check "line: a poor read" line_is 'Please retry fingerprint scan' '' 'Touch the reader again'
check "line: too quick" line_is 'Swipe too short - try again' '' 'Too quick. Touch the reader again'
check "line: off centre" line_is 'Finger not centered - try again' '' 'Place your finger in the middle of the reader'
check "line: lift and again" line_is 'Remove your finger and try again' '' 'Lift your finger, then touch the reader again'
check "line: stopped after too many tries, never its last 'try again' (CodeRabbit on #383)" \
    line_is 'Could not match fingerprint. Try again.' 'Fingerprint auth disabled (too many failed attempts)' 'Too many tries with a finger. Type your password'
check "line: the reader gone" line_is 'Reading your finger' 'Fingerprint device disconnected' 'The reader is gone. Type your password'
check "line: stopped for another reason" line_is 'Could not match fingerprint. Try again.' 'Fingerprint auth disabled (unknown error)' 'The reader stopped. Type your password'
check "line: stopped, failing to start again" line_is 'Could not match fingerprint. Try again.' 'Fingerprint auth disabled (failed to restart)' 'The reader stopped. Type your password'
check "line: words it does not know, as they are" line_is 'Something new' '' 'Something new'
run -- bogus
check "an unknown word is refused" test "$rc" -eq 2

# The skel lock screen.
block() { # block FILE TEXT: the block (from its header to its closing brace) holding TEXT
    awk -v want="$2" '/^[a-z-]+ \{/ { b = ""; inb = 1 } inb { b = b $0 "\n" } /^\}/ { if (inb && index(b, want)) printf "%s", b; inb = 0 }' "$1"
}
glyph=$(block "$SKEL" 'lock-fingerprint glyph')
check "lock: the glyph is a label run once from lock-fingerprint" grep -qx '    text = cmd\[update:0\] /usr/share/simurvan/bin/lock-fingerprint glyph' <<<"$glyph"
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
prompt=$(block "$SKEL" 'lock-fingerprint line')
check "lock: the reader's line under the card, written again as hyprlock's words change" \
    grep -qxF '    text = cmd[update:0:1] /usr/share/simurvan/bin/lock-fingerprint line "$FPRINTPROMPT" "$FPRINTFAIL"' <<<"$prompt"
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
# Its verdicts counted, and it must reach its end: a font it cannot read
# (missing, cut short) stops it early, with fewer verdicts or none and a
# failing exit, and that fails too (Greptile on #383).
font_out=$(font_checks 2>&1)
font_rc=$?
while read -r verdict name; do
    case $verdict in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name" ;;
        *) ;;
    esac
done <<<"$font_out"
check "font: every check reached (6 verdicts, exit 0)" \
    bash -c '[[ $1 == 0 && $(grep -cE "^(PASS|FAIL) " <<<"$2") == 6 ]]' _ "$font_rc" "$font_out"

check "font: shipped where fontconfig looks (stage.sh)" \
    grep -qF 'install -Dm644 -- "$f" "$DEST/usr/share/fonts/simurvan/${f##*/}"' "$ROOT/packaging/stage.sh"
check "the programs it runs come on the medium (ADR 0324)" \
    bash -c 'for p in fc-list fprintd-list timeout grep; do grep -qP "^$p\t" "$1" || exit 1; done' _ "$ROOT/packaging/programs.tsv"
check "the record is written and indexed" \
    bash -c 'test -f "$1/docs/adr/0326-the-lock-screen-reads-a-finger.md" && grep -qF "0326-the-lock-screen-reads-a-finger.md" "$1/docs/adr/README.md"' _ "$ROOT"
check "CI runs this test (a host file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/lock_fingerprint_test.sh) == *host* ]]' _ "$ROOT"

printf 'lock fingerprint: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
