#!/usr/bin/env bash
# tests/e2e/qmp_shots.py against a stand-in QEMU monitor: the screenshot
# helper ends when the VM goes away, also after its last frame while it
# still waits for a marker to type on (2026-12-03: an install drew 400
# frames before its reboot, the helper outlived QEMU and the ISO E2E job
# hung until it was cancelled). A screen the guest asks for is acknowledged
# where the guest can read it (QMP_SHOT_ACKS).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SHOTS=$ROOT/tests/e2e/qmp_shots.py
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
monitor_pid=
trap '[[ -n $monitor_pid ]] && kill "$monitor_pid" 2>/dev/null; rm -rf -- "$work"' EXIT
# The stand-in monitor: a QMP greeting, then an answer to each command;
# every screendump writes a picture unlike the one before. After FRAMES
# screendumps it answers EXTRA more commands of any kind, then hangs up,
# as QEMU does when the guest powers off (-no-reboot).
cat >"$work/monitor.py" <<'PY'
import json
import os
import socket
import sys

path, frames, extra = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
dumps = 0
after = 0
for line in stream:
    command = json.loads(line)
    if command.get("execute") == "screendump":
        dumps += 1
        with open(command["arguments"]["filename"], "wb") as picture:
            picture.write(b"frame %d" % dumps)
    elif dumps >= frames:
        after += 1
    stream.write(json.dumps({"return": {}}) + "\n")
    stream.flush()
    if dumps >= frames and after >= extra:
        break
conn.close()
server.close()
os.unlink(path)
PY

run() { # run FRAMES EXTRA [LOG MARKER TEXT]: the helper's exit code, 124 when it outlived the monitor
    local frames=$1 extra=$2 waited
    shift 2
    rm -rf -- "$work/shots" "$work/qmp.sock"
    python3 "$work/monitor.py" "$work/qmp.sock" "$frames" "$extra" &
    monitor_pid=$!
    timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 0 "$@"
    waited=$?
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    return "$waited"
}

: >"$work/serial.log"
run 30 0 "$work/serial.log" E2E-GREETER-READY secret
check "the VM exits before the frame limit: the helper ends" test $? -eq 0
check "a frame kept for each change" test "$(find "$work/shots" -name 'vm-*.png' | wc -l)" -eq 30

# ADR 0401: the login bench asks for no periodic picture (an interval of
# 3600 s) and the VM powers off long after the watch ended; the helper
# ended an hour later, so each boot took an hour and the bench timed out
# after two (run 52997763689). It ends when the VM goes, between pictures.
rm -rf -- "$work/shots" "$work/qmp.sock"
python3 "$work/monitor.py" "$work/qmp.sock" 1 0 &
monitor_pid=$!
timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 3600
check "the VM exits between pictures an hour apart: the helper ends" test $? -eq 0
kill "$monitor_pid" 2>/dev/null
wait "$monitor_pid" 2>/dev/null
monitor_pid=

# Greptile on #491: the wait never runs past the next picture. On the
# helper's own clock, pictures 1.5 s apart are taken at 0, 1.5, 3 and
# 4.5 s (named by whole seconds), not 2 s apart.
rm -rf -- "$work/shots" "$work/qmp.sock"
python3 "$work/monitor.py" "$work/qmp.sock" 4 0 &
monitor_pid=$!
QMP_CLOCK=virtual timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 1.5
check "pictures keep their interval between idle turns" \
    test "$(find "$work/shots" -name 'vm-*.png' -printf '%f\n' | sort | tr '\n' ' ')" = "vm-001-0000s.png vm-002-0001s.png vm-003-0003s.png vm-004-0004s.png "
kill "$monitor_pid" 2>/dev/null
wait "$monitor_pid" 2>/dev/null
monitor_pid=

run 400 3 "$work/serial.log" E2E-GREETER-READY secret
check "the VM exits after the frame limit, marker never seen: the helper ends" test $? -eq 0
check "no frame past the limit" test "$(find "$work/shots" -name 'vm-*.png' | wc -l)" -eq 400

run 400 0
check "nothing to type: the helper ends at the frame limit" test $? -eq 0

# A screen the guest asks for is acknowledged once it is taken, where the
# guest reads it (iso-live.sh waits for it before it changes the screen).
mkdir -p -- "$work/acks"
printf 'ISO-E2E: E2E-SHOT installer-9-done\n' >"$work/serial.log"
QMP_SHOT_ACKS=$work/acks run 30 0 "$work/serial.log" E2E-GREETER-READY secret
check "an asked-for screen: the helper ends" test $? -eq 0
check "the asked-for screen is saved" test -s "$work/shots/installer-9-done.png"
check "the asked-for screen is acknowledged" grep -qx taken "$work/acks/installer-9-done"
check "nothing else is acknowledged" test "$(find "$work/acks" -type f | wc -l)" -eq 1

# Audit FLAKE-6: the serial log is read while QEMU writes it, so its last
# line can be cut. A line is acted on only once it is whole (ISO E2E run
# 48510689602, Install job: "E2E-SHOT installer-13-repair-doct" was read
# half written, that screen was saved and acknowledged under the cut name,
# and the guest waited for installer-13-repair-doctor in vain). Here the
# line comes in two writes 1.5 s apart while the helper reads every 0.05 s.
rm -rf -- "$work/acks" "$work/shots" "$work/qmp.sock"
mkdir -p -- "$work/acks"
printf 'ISO-E2E: E2E-SHOT installer-13-repair-doct' >"$work/serial.log"
python3 "$work/monitor.py" "$work/qmp.sock" 100 0 &
monitor_pid=$!
(sleep 1.5 && printf 'or\n' >>"$work/serial.log") &
QMP_SHOT_ACKS=$work/acks timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 0.05 "$work/serial.log" E2E-GREETER-READY secret
check "FLAKE-6: a line written in two parts: the helper ends" test $? -eq 0
wait "$monitor_pid" 2>/dev/null
monitor_pid=
check "FLAKE-6: the screen is saved under its whole name" test -s "$work/shots/installer-13-repair-doctor.png"
check "FLAKE-6: ... and acknowledged under it" grep -qx taken "$work/acks/installer-13-repair-doctor"
check "FLAKE-6: nothing is taken under the cut name" test ! -e "$work/shots/installer-13-repair-doct.png"
check "FLAKE-6: ... nor acknowledged" test ! -e "$work/acks/installer-13-repair-doct"
# Keys too: a cut E2E-KEYS line would type only its first part.
check "FLAKE-6: the cut line is never read as a line (keys)" python3 - "$ROOT/tests/e2e" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import qmp_shots
lines = qmp_shots.whole_lines(b"E2E: one\nE2E-KEYS {ret}{u")
assert lines == ["E2E: one"], lines
assert qmp_shots.whole_lines(b"E2E-KEYS {up}\n") == ["E2E-KEYS {up}"]
assert qmp_shots.whole_lines(b"") == []
PY

# The desktop's keys: Super held with a key (ADR 0036's E2E opens Nautilus
# with Super+E, as a person does).
keys() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import qmp_shots; print(qmp_shots.keys_of(sys.argv[2], sys.argv[3]))' "$ROOT/tests/e2e" "$1" "$2"; }
check "{super-e} is Super with E" test "$(keys '{super-e}' us)" = "[['meta_l', 'e']]"
check "and types nothing else" test "$(keys 'a{super-1}' de)" = "[['a'], ['meta_l', '1']]"
check "an unknown name types nothing" test "$(keys '{super-?}{hyper-e}' us)" = "[]"
# The terminal (Super+Enter) and a window to workspace 2 and back
# (Super+Shift+digit), as keys.lua binds them.
check "{super-space} is Super with Space (the launcher)" test "$(keys '{super-space}{space}' de)" = "[['meta_l', 'spc'], ['spc']]"
check "{super-t} and {super-q} are Super with T and Q on either keyboard" test "$(keys '{super-t}{super-q}' de)" = "[['meta_l', 't'], ['meta_l', 'q']]"
check "{super-ret} is Super with Enter" test "$(keys '{super-ret}' de)" = "[['meta_l', 'ret']]"
check "{super-shift-2} is Super and Shift with 2" test "$(keys '{super-shift-2}{super-shift-1}' de)" = "[['meta_l', 'shift', '2'], ['meta_l', 'shift', '1']]"
# ADR 0228: a panel's key is Super and Ctrl with a letter or Escape; Delete
# forgets a saved Wi-Fi network in its panel.
check "{super-ctrl-w} is Super and Ctrl with W (the Wi-Fi panel)" test "$(keys '{super-ctrl-w}' de)" = "[['meta_l', 'ctrl', 'w']]"
# ADR 0229: the Keys panel looks a key up by Ctrl alone with it (SUPER is
# Hyprland's before the panel sees it).
check "{ctrl-d} is Ctrl with D, no Super" test "$(keys '{ctrl-d}' de)" = "[['ctrl', 'd']]"
check "{ctrl-shift-d} and {ctrl-} type nothing" test "$(keys '{ctrl-shift-d}{ctrl-}' us)" = "[]"
check "{super-ctrl-esc} is Super and Ctrl with Escape (the power panel)" test "$(keys '{super-ctrl-esc}' us)" = "[['meta_l', 'ctrl', 'esc']]"
check "{super-ctrl-} and {super-ctrl} type nothing" test "$(keys '{super-ctrl-}{super-ctrl}' us)" = "[]"
check "{del} is Delete" test "$(keys '{del}{del}' de)" = "[['delete'], ['delete']]"
check "Super with two keys or an unknown key types nothing" test "$(keys '{super-ab}{super-shift-}{super-shift-?}{super--}' us)" = "[]"

# The handoff watch (ADR 0040, ADR 0041): a stand-in monitor that shows
# the screens SEQ names, one per raw (PPM) screendump. An item @LINE is no
# screen: LINE is written to LOG once the screen before it was shown, as
# the guest says it. A SEQ without one gets the guest's ready line after
# its last screen. It hangs up after the first PNG screendump that comes
# once every line was written and every screen shown, or at an item @QUIT
# (the VM powered off while only the watch's PPM screens are asked for).
# check_handoff.py judges what was seen.
cat >"$work/screens.py" <<'PY'
import json
import os
import socket
import sys

path, seq, log = sys.argv[1], sys.argv[2].split(","), sys.argv[3]
if not any(k.startswith("@") for k in seq):
    seq.append("@E2E-GREETER-READY")
W, H = 640, 400
# ADR 0070: the boot screen is the Simurgh in saffron on Zafaran night; the
# greeter rising out of it is a dark screen that is not flat. ADR 0072: the
# login screen is the boot screen with the login field's hairline under
# the bird, where check_splash.field_layout puts it at this size (ADR 0179:
# row 316, 274..366, 0.66 of the bird wide, well under it); the bird is its
# box, 250..390, 120..256. The boot screen
# asking for the passphrase draws the same field. Each screen is made once.
NIGHT, SAFFRON, RISEN = (26, 29, 36), (217, 182, 108), (48, 52, 62)
LINE = (316, 274, 366)
made = {}


def screen(kind):
    if kind in made:
        return made[kind]
    rows = []
    for y in range(H):
        f = y / (H - 1)
        for x in range(W):
            if kind == "black":
                p = (0, 0, 0)
            elif kind in ("splash", "greeter"):
                p = SAFFRON if 250 <= x < 390 and 120 <= y < 256 else NIGHT
                if kind == "greeter" and y == LINE[0] and LINE[1] <= x < LINE[2]:
                    p = SAFFRON
            elif kind == "rising":
                p = tuple(round(NIGHT[k] + (RISEN[k] - NIGHT[k]) * f) for k in range(3))
            elif kind == "night":
                p = NIGHT
            elif kind == "text":
                # The console on the night with a word on it: thin
                # glyphs, as the text login's (a few pixels of 256,000).
                p = (170, 170, 170) if y == 12 and x in (12, 20, 28, 36) else NIGHT
            elif kind == "blank":
                p = (17, 17, 17)
            else:
                p = (246, 243, 236)
            rows.append(bytes(p))
    made[kind] = b"P6\n%d %d\n255\n" % (W, H) + b"".join(rows)
    return made[kind]


server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
screens = [k for k in seq if not k.startswith("@")]
pos, last = 0, screens[-1]
for line in stream:
    command = json.loads(line)
    end = False
    if command.get("execute") == "screendump":
        args = command["arguments"]
        if args.get("format") == "ppm":
            while pos < len(seq) and seq[pos].startswith("@"):
                pos += 1
            kind = seq[pos] if pos < len(seq) else last
            with open(args["filename"], "wb") as picture:
                picture.write(screen(kind))
            pos += 1
            if pos < len(seq) and seq[pos] == "@QUIT":
                end = True
            while pos < len(seq) and seq[pos].startswith("@"):
                with open(log, "a") as l:
                    l.write("E2E: PASS ...\n" + seq[pos][1:] + "\n")
                pos += 1
        else:
            with open(args["filename"], "wb") as picture:
                picture.write(b"png %d" % pos)
            end = pos >= len(seq)
    stream.write(json.dumps({"return": {}}) + "\n")
    stream.flush()
    if end:
        break
conn.close()
server.close()
os.unlink(path)
PY
watch() { # watch SEQ [ARGS...]: the helper with the handoff watch; then check_handoff.py's verdict
    local seq=$1
    shift
    rm -rf -- "$work/shots" "$work/qmp.sock" "$work/handoff.tsv"
    : >"$work/boot.log"
    python3 "$work/screens.py" "$work/qmp.sock" "$seq" "$work/boot.log" &
    monitor_pid=$!
    QMP_CLOCK=virtual QMP_WATCH=$work/handoff.tsv QMP_WATCH_EVERY=0.02 timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" boot1 "${SHOT_EVERY:-0.5}" "$work/boot.log" "$@"
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    python3 "$ROOT/tests/e2e/check_handoff.py" "$work/handoff.tsv" >"$work/verdict"
}
kinds() { grep -v '^[#s]' "$work/handoff.tsv" | cut -f2 | uniq | paste -sd, -; }
# check_handoff.name_fields on its own: rows and marks as read_tsv reads them.
named() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from check_handoff import name_fields; rows = [(float(i), k) for i, k in enumerate(sys.argv[2].split(","))]; marks = [(m.split("@")[0], 0.0, int(m.split("@")[1])) for m in sys.argv[3:]]; print(",".join(k for _, k in name_fields(rows, marks)))' "$ROOT/tests/e2e" "$@"; }
check "name_fields: the field at the ready line and after it is the greeter, an earlier one the boot screen" test "$(named splash,field,splash,field,field,field E2E-GREETER-READY@5)" = "splash,splash,splash,greeter,greeter,greeter"
check "name_fields: a field after the ready line is the greeter" test "$(named splash,field,splash,field E2E-GREETER-READY@3)" = "splash,splash,splash,greeter"
check "name_fields: no ready line, a field is named nothing (never taken as the login screen)" test "$(named splash,field,field)" = "splash,field,field"


watch black,splash,splash,splash,night,night,light,light
check "the boot screen, its night, the login screen: no black frame" test $? -eq 0
check "every screen sorted" test "$(kinds)" = "black,splash,night,light"
check "the watch ends at the ready line" grep -qx '# E2E-GREETER-READY at [0-9.]*' "$work/handoff.tsv"
check "the verdict says what was between" grep -q 'between: splash -> night -> light' "$work/verdict"
check "the first screen of each kind is kept" test -s "$work/shots/$(grep -P '\tlight\t' "$work/handoff.tsv" | head -n1 | cut -f5)"
check "the black screen before the boot screen does not count" grep -q '^no black frame' "$work/verdict"

# ADR 0072: the login screen is the Simurgh with its field, not a light
# screen: sorted greeter, and the boot screen's verdict ends at it.
watch black,splash,splash,night,greeter,greeter
check "the boot screen, its night, the login screen of ADR 0072: no black frame" test $? -eq 0
check "the Simurgh with the field's hairline is a field, the bird alone the boot screen" test "$(kinds)" = "black,splash,night,field"
check "the verdict ends at the greeter" grep -q 'between: splash -> night -> greeter' "$work/verdict"

# ADR 0072, 2026-12-10: no lock and no eye, so the boot screen asking for
# the passphrase and the login screen are the same picture. The field on
# the screen when the guest says E2E-GREETER-READY is the login screen; a
# field over before it (the passphrase) is the boot screen.
watch black,splash,greeter,greeter,splash,splash,greeter,greeter
check "the passphrase, then the login screen: no black frame" test $? -eq 0
check "both fields are sorted field" test "$(kinds)" = "black,splash,field,splash,field"
check "the passphrase's field is the boot screen, the field at the ready line the login screen" grep -q 'between: splash -> greeter;' "$work/verdict"
risen=$(grep -o 'login screen risen [0-9.]*' "$work/verdict" | grep -o '[0-9.]*$')
second=$(awk -F'\t' '!/^[#s]/ && $2 == "field" && prev == "splash" && seen { print $1; exit } !/^[#s]/ { if ($2 == "field") seen = 1; prev = $2 }' "$work/handoff.tsv")
# The TSV's time rounded as check_handoff.py rounds it (a Python float,
# "{:.2f}"), never with bash's printf: that one reads the time as a long
# double (80 bits on x86_64) and rounds a time ending in 5 at the third
# decimal the other way about half the time (0.155 is 0.15 as a double,
# 0.16 as an x86 long double), so this check failed by chance on the
# x86_64 runners (CI Shell jobs 150108528062, 150117405129 on PR #194).
two() { python3 -c 'import sys; print(f"{float(sys.argv[1]):.2f}")' "$1"; }
check "the login screen rose at the second field, not the passphrase's" test -n "$second" -a "$(two "$second")" = "$risen"
# ... also when that time ends in 5 at the third decimal: the same watch,
# its times moved so the second field is at 0.155 s.
awk -F'\t' -v OFS='\t' -v k="$(awk -F'\t' '!/^[#s]/ { n++ } !/^[#s]/ && $2 == "field" && prev == "splash" && seen { print n; exit } !/^[#s]/ { if ($2 == "field") seen = 1; prev = $2 }' "$work/handoff.tsv")" \
    '/^#/ { sub(/ at [0-9.]*$/, " at 9.999") } !/^[#s]/ { n++; $1 = sprintf("%.3f", 0.155 + 0.02 * (n - k)) } { print }' "$work/handoff.tsv" >"$work/handoff-155.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" "$work/handoff-155.tsv" >"$work/verdict-155"
risen=$(grep -o 'login screen risen [0-9.]*' "$work/verdict-155" | grep -o '[0-9.]*$')
second=$(awk -F'\t' '!/^[#s]/ && $2 == "field" && prev == "splash" && seen { print $1; exit } !/^[#s]/ { if ($2 == "field") seen = 1; prev = $2 }' "$work/handoff-155.tsv")
check "... at 0.155 s too (rounded as check_handoff.py rounds it)" test "$second" = 0.155 -a "$(two "$second")" = "$risen"

watch black,splash,splash,black,night,light,light
check "a black frame between the boot screen and the login screen fails" test $? -eq 1
check "and says when" grep -q '1 black screen(s) after the boot screen' "$work/verdict"
check "the black frame is kept to look at" test "$(find "$work/shots" -name 'boot1-handoff-*-black.png' | wc -l)" -eq 2
check "with the boot screen just before it" test "$(find "$work/shots" -name 'boot1-handoff-*-splash.png' | wc -l)" -eq 2

watch black,night,light,light
check "no boot screen seen: fails" test $? -eq 1
check "and says so" grep -q 'the boot screen was never seen' "$work/verdict"

watch black,splash,splash,night,night
check "no login screen after the boot screen: fails" test $? -eq 1

# Screens taken too far apart cannot tell: a gap over the limit fails.
printf '%s\n' 'seconds	kind	black	mean	png' '1.0	splash	0	0,0,0	-' '2.0	dark	0	0,0,0	-' '2.1	light	0	0,0,0	-' >"$work/sparse.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" "$work/sparse.tsv" >"$work/verdict"
check "a 1 s gap is too wide to tell" test $? -eq 1
check "and says so" grep -q 'not watched closely enough' "$work/verdict"

# ADR 0041: the watch goes on past the login screen, through the password,
# to the desktop. The marks come into the TSV in order, at their times;
# the 0040 verdict still judges only up to the login screen.
held() { python3 "$ROOT/tests/e2e/check_handoff.py" --held "$work/handoff.tsv" >"$work/held"; }
marks() { sed -n 's/^# \(.*\) at [0-9.]*$/\1/p' "$work/handoff.tsv" | paste -sd, -; }
export QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=0.05
watch black,splash,splash,night,text,blank,light,light,@E2E-GREETER-READY,light,night,light,@E2E-DESKTOP-SHOWN,light \
    E2E-GREETER-READY secret
check "watched to the desktop: the night console still passes ADR 0040" test $? -eq 0
check "the marks in order: ready, typed, desktop" test "$(marks)" = "E2E-GREETER-READY,typed,E2E-DESKTOP-SHOWN"
check "the console with text on it is text, an empty dark screen blank" test "$(kinds)" = "black,splash,night,text,blank,light,night,light"
check "the marks' times go forward" bash -c "sed -n 's/^# .* at //p' '$work/handoff.tsv' | sort -c -g"
held
check "but its frame was not held (ADR 0041)" test $? -eq 1
check "the verdict names each kind not held, before the login screen" grep -q 'boot screen -> login screen: night x1 ([0-9.-]* s), text x1 ([0-9.-]* s), blank x1' "$work/held"
check "and after the password" grep -q 'password -> desktop: night x1' "$work/held"
check "a night frame shown again is kept to look at" test "$(find "$work/shots" -name 'boot1-handoff-*-night.png' | wc -l)" -eq 2

watch black,splash,splash,rising,light,light,@E2E-GREETER-READY,light,light,light,@E2E-DESKTOP-SHOWN,light E2E-GREETER-READY secret
held
check "the boot screen handed on to the login screen and the desktop: held" test $? -eq 0
check "and says both spans" grep -q '^held: boot screen .* to login screen .*; password .* to desktop ' "$work/held"
# The watches here run on the helper's virtual clock (QMP_CLOCK=virtual):
# a screen's time is what the helper's loop waited, not how long a runner
# busy with other test files took (CI's test (fast-2), 2026-12-31: this
# verdict failed on a 0.75 s gap the runner made). The same watch again,
# with the machine kept busy beside it, writes the very same times.
cut -f1 "$work/handoff.tsv" | sed 's/^# .* at /# /' >"$work/times-1"
hog=$(python3 -c 'import os; print(max(2, os.cpu_count() or 2))')
hogs=()
for ((i = 0; i < hog; i++)); do timeout 20 sh -c 'while :; do :; done' & hogs+=($!); done
watch black,splash,splash,rising,light,light,@E2E-GREETER-READY,light,light,light,@E2E-DESKTOP-SHOWN,light E2E-GREETER-READY secret
kill "${hogs[@]}" 2>/dev/null; wait "${hogs[@]}" 2>/dev/null
held
check "... also with every CPU busy beside it: held" test $? -eq 0
cut -f1 "$work/handoff.tsv" | sed 's/^# .* at /# /' >"$work/times-2"
check "... with the very same times: the busy machine moves no screen" cmp -s "$work/times-1" "$work/times-2"

watch black,splash,splash,light,light,@E2E-GREETER-READY,light,light E2E-GREETER-READY secret
held
check "the desktop never said shown: not held" test $? -eq 1
check "and says so" grep -q 'E2E-DESKTOP-SHOWN never came' "$work/held"

# ADR 0180: a boot with no boot screen (check_handoff.py --nosplash): the
# firmware's screens, then the kernel's night, then the login screen
# rising out of it; never the boot screen, never a console with text.
nosplash() { # nosplash KINDS...: a TSV of those kinds 0.1 s apart, the login screen named by its mark; then its verdict
    local t=0 k
    { printf 'seconds\tkind\tblack\tmean\tpng\n'
      for k in "$@"; do
          if [[ $k == @* ]]; then printf '# %s at %s\n' "${k#@}" "$t"; continue; fi
          printf '%s\t%s\t0\t0,0,0\t-\n' "$t" "$k"
          t=$(python3 -c "print(round($t + 0.1, 3))")
      done; } >"$work/nosplash.tsv"
    python3 "$ROOT/tests/e2e/check_handoff.py" --nosplash "$work/nosplash.tsv" >"$work/verdict"
}
nosplash black dark light black night night night dark field field @E2E-GREETER-READY field
check "0180: firmware, the night, the login screen rising: straight to the login screen" test $? -eq 0
check "0180: and says when each came" grep -q '^straight to the login screen: firmware 0-0.40 s: black -> dark -> light -> black; the night from 0.40 s, login screen 0.80 s' "$work/verdict"
nosplash black night night black night field @E2E-GREETER-READY field
check "0180: a black frame in the night passes (a mode set)" test $? -eq 0
nosplash black night night modeset night field @E2E-GREETER-READY field
check "0183: the night through the card's mode set passes (main's 0f03f344 frame at 3.24 s)" test $? -eq 0
nosplash black modeset field @E2E-GREETER-READY field
check "0183: the mode set's frame is not the kernel's night" test $? -eq 1
nosplash black night splash splash night field @E2E-GREETER-READY field
check "0180: the boot screen before the login screen fails" test $? -eq 1
check "0180: and says so" grep -q 'the boot screen was shown before the login screen: x2' "$work/verdict"
nosplash black night field night field @E2E-GREETER-READY field
check "0180: a passphrase's field before the login screen fails" test $? -eq 1
nosplash black night text night field @E2E-GREETER-READY field
check "0180: a console with text fails" test $? -eq 1
check "0180: and names it" grep -q 'between the night and the login screen: text x1' "$work/verdict"
nosplash black night blank night field @E2E-GREETER-READY field
check "0180: an empty screen of another colour fails" test $? -eq 1
nosplash black light black field @E2E-GREETER-READY field
check "0180: the kernel's night never seen fails" test $? -eq 1
nosplash black night night night
check "0180: no login screen fails" test $? -eq 1
check "0180: and says so" grep -q 'the login screen was never seen' "$work/verdict"
printf '%s\n' 'seconds	kind	black	mean	png' '1.0	night	0	0,0,0	-' '2.0	night	0	0,0,0	-' '2.1	field	0	0,0,0	-' '# E2E-GREETER-READY at 2.2' >"$work/sparse-nosplash.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" --nosplash "$work/sparse-nosplash.tsv" >"$work/verdict"
check "0180: a 1 s gap is too wide to tell" test $? -eq 1
# The boot with no boot screen's second span alone (--held-from-login).
watch black,night,night,light,light,@E2E-GREETER-READY,light,light,light,@E2E-DESKTOP-SHOWN,light E2E-GREETER-READY secret
python3 "$ROOT/tests/e2e/check_handoff.py" --held-from-login "$work/handoff.tsv" >"$work/held"
check "0180: --held-from-login judges the password to the desktop alone" test $? -eq 0
check "0180: and says the boot is --nosplash's" grep -q "no boot screen (ADR 0180)" "$work/held"
python3 "$ROOT/tests/e2e/check_handoff.py" --held "$work/handoff.tsv" >"$work/held"
check "0180: --held still wants the boot screen" test $? -eq 1

# A watch that never hears its last line ends by itself (QMP_WATCH_LIMIT),
# counted from the last mark: never before the first one (a passphrase
# asked on the boot screen takes its time).
# (The PNG screens every 2 s here: the stand-in hangs up at the first one
# after its last screen, which must come after the limit.)
QMP_WATCH_LIMIT=0.3 SHOT_EVERY=2 watch splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,splash,light,light,light
check "the watch limit ends a watch whose last line never comes" grep -q '^# watch limit, E2E-DESKTOP-SHOWN not seen at ' "$work/handoff.tsv"
check "but only after the first mark: every screen before it was taken" test "$(grep -cP '\tsplash\t' "$work/handoff.tsv")" -eq 20
check "and the limit is counted from that mark" python3 -c '
import sys
marks = {l[2:].rsplit(" at ", 1)[0]: float(l.rsplit(" at ", 1)[1]) for l in open(sys.argv[1]) if l.startswith("# ")}
sys.exit(0 if marks["watch limit, E2E-DESKTOP-SHOWN not seen"] - marks["E2E-GREETER-READY"] >= 0.3 else 1)' "$work/handoff.tsv"
unset QMP_WATCH_UNTIL QMP_WATCH_MARKS QMP_WATCH_TAIL

# The limit is measured on the times the TSV keeps (milliseconds): a stop
# 0.30005 s after a mark at 1.2345001 s reads 1.535 - 1.235, which in
# floating point is under 0.3 (2026-12-06: this check failed on CI one run
# in several). Driven by hand, with no clock: the same numbers every run.
check "the limit holds on the times as written, not only unrounded" python3 - "$ROOT/tests/e2e" "$work" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
from check_handoff import Watcher
work = sys.argv[2]
log = os.path.join(work, "limit-serial.log")
open(log, "wb").write(b"E2E-GREETER-READY\n")
tsv = os.path.join(work, "limit.tsv")
w = Watcher(tsv, work, "limit", log, "E2E-DESKTOP-SHOWN", 0.1, marks=["E2E-GREETER-READY"], limit=0.3)
w.take_marks(1.2345001)
t = 1.2345001
while not w.take_marks(t):
    t += 0.30005 if t < 1.3 else 0.0001
w.tsv.close()
marks = {l[2:].rsplit(" at ", 1)[0]: float(l.rsplit(" at ", 1)[1]) for l in open(tsv) if l.startswith("# ")}
sys.exit(0 if marks["watch limit, E2E-DESKTOP-SHOWN not seen"] - marks["E2E-GREETER-READY"] >= 0.3 else 1)
PY

# ADR 0070's boot from power-on to the installer
# (tests/e2e/bootframes-x86_64.sh): the watch with no serial log, ended by
# QEMU going away, every screen taken as PPM. QEMU writes a PNG screendump
# in its main thread with the big lock held, so ten PNGs a second at
# 2560x1600 slowed the very boot they watched (run 48280607667: the
# firmware's screen held until 7.3, 9.1 and 12 s at the three sizes). The
# boot watch asks for one PNG, at the start, and is judged on the screens'
# own times (check_handoff.py --boot).
bootwatch() { # bootwatch SEQ [FIRST_LIGHT [HANDOVER]]: the boot watch as bootframes-x86_64.sh runs it; then its verdict
    local seq=$1
    shift
    rm -rf -- "$work/shots" "$work/qmp.sock" "$work/boot.tsv"
    python3 "$work/screens.py" "$work/qmp.sock" "$seq,@QUIT" /dev/null &
    monitor_pid=$!
    QMP_CLOCK=virtual QMP_WATCH=$work/boot.tsv QMP_WATCH_EVERY=0.02 timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" boot 86400 /dev/null
    kill "$monitor_pid" 2>/dev/null
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    python3 "$ROOT/tests/e2e/check_handoff.py" --boot "$work/boot.tsv" "$@" >"$work/verdict"
}
BF=$ROOT/tests/e2e/bootframes-x86_64.sh
# The script's own lines, $ and all.
# shellcheck disable=SC2016
{
    check "bootframes-x86_64.sh takes its screens through the watch (PPM)" \
        grep -qF 'QMP_WATCH="$shots/boot.tsv" QMP_WATCH_EVERY="$EVERY"' "$BF"
    check "with one PNG screendump, at the start" grep -qF '"$sock" "$shots" boot 86400 /dev/null &' "$BF"
    check "and judges them with check_handoff.py --boot" grep -qF 'check_handoff.py" --boot "$1" "$FIRST_LIGHT" "$HANDOVER"' "$BF"
    check "the watch asks QEMU for PPM" grep -qF '"execute": "screendump", "arguments": {"filename": self.tmp, "format": "ppm"}' "$ROOT/tests/e2e/check_handoff.py"
}

bootwatch black,black,night,splash,splash,splash,splash,night,rising,rising
check "the Simurgh from first light to the installer: passes" test $? -eq 0
check "every screen is in the TSV, with its time" test "$(grep -cP '^[0-9.]+\t' "$work/boot.tsv")" -ge 10
check "one PNG screendump, the first screen" test "$(find "$work/shots" -name 'boot-[0-9]*.png' | wc -l)" -eq 1
check "the verdict says when the installer came" grep -q 'the installer at [0-9.]* s after [0-9.]* s of night' "$work/verdict"

bootwatch black,black,night,splash,splash,splash,night,rising 0.01
check "the Simurgh later than the first-light limit fails" test $? -eq 1
check "and says when it came" grep -q '^the Simurgh first showed at [0-9.]* s, later than 0.01 s' "$work/verdict"

bootwatch black,splash,splash,splash,black,splash,splash,night,rising
check "a black frame under the Simurgh fails" test $? -eq 1
check "and names its PNG" grep -q '^black after the boot screen at [0-9.]* s, boot-handoff-[0-9.]*s-black.png' "$work/verdict"

# Run 48280607667 at 2560x1600, as the watch takes it: the GPU driver's
# first mode set left a mostly black, torn frame ("dark") between Simurgh
# frames at 23 s, long before the installer.
python3 - "$ROOT/tests/e2e" >"$work/verdict" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from check_handoff import judge_boot
rows = [(0.0, "black"), (5.0, "night")] + [(5.5 + i * 0.1, "splash") for i in range(176)]
rows += [(23.1, "dark")] + [(23.2 + i * 0.1, "splash") for i in range(148)]
rows += [(38.0, "night"), (38.3, "dark")]
ok, what = judge_boot(rows, 10, 1.5)
print(what)
sys.exit(0 if ok else 1)
PY
check "a torn frame between Simurgh frames, long before the installer, fails" test $? -eq 1
check "and says where the Simurgh left the screen" grep -q '^the Simurgh left the screen at 23.10 s (dark), 15.20 s before the installer' "$work/verdict"

printf 'seconds\tkind\tblack\tmean\tpng\n0.0\tblack\t1\t0,0,0\t-\n4.0\tsplash\t0\t0,0,0\t-\n5.0\tsplash\t0\t0,0,0\t-\n5.1\tdark\t0\t0,0,0\t-\n' >"$work/sparse-boot.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" --boot "$work/sparse-boot.tsv" >"$work/verdict"
check "a boot watched a second apart cannot tell (3, never a pass or a fail; ADR 0151)" test $? -eq 3
check "and says so" grep -q '^not watched closely enough to tell (a gap of 1.00 s' "$work/verdict"
# A black frame and a wide gap in one watch: what was seen fails, the gap
# does not make it a "cannot tell" that would be watched again.
printf 'seconds\tkind\tblack\tmean\tpng\n0.0\tblack\t1\t0,0,0\t-\n4.0\tsplash\t0\t0,0,0\t-\n4.1\tblack\t1\t0,0,0\t-\n5.1\tsplash\t0\t0,0,0\t-\n5.2\tdark\t0\t0,0,0\t-\n' >"$work/black-sparse-boot.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" --boot "$work/black-sparse-boot.tsv" >"$work/verdict"
check "a black frame in a sparse watch still fails (1, not 3)" test $? -eq 1
# The Simurgh gone to night 5 s before the installer, in a watch with a
# 3 s gap: the early handover seen fails, the gap does not make it a
# "cannot tell" that is watched again until a watch passes (audit RV-UI-2).
printf 'seconds\tkind\tblack\tmean\tpng\n0.0\tblack\t1\t0,0,0\t-\n4.0\tsplash\t0\t0,0,0\t-\n4.1\tnight\t0\t0,0,0\t-\n4.2\tnight\t0\t0,0,0\t-\n6.0\tnight\t0\t0,0,0\t-\n9.0\tnight\t0\t0,0,0\t-\n9.1\tdark\t0\t0,0,0\t-\n' >"$work/early-sparse-boot.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" --boot "$work/early-sparse-boot.tsv" >"$work/verdict"
check "an early handover in a sparse watch still fails (1, not 3)" test $? -eq 1
check "and says where the Simurgh left the screen" grep -q '^the Simurgh left the screen at 4.10 s (night), 5.00 s before the installer' "$work/verdict"
python3 "$ROOT/tests/e2e/check_handoff.py" --boot "$work/nonexistent.tsv" 2>/dev/null
check "a boot TSV that cannot be read is 2, never a pass" test $? -eq 2

# A TSV of an ADR 0040 watch (to the ready line only): the password was
# never watched, so it is not held, and the 0040 verdict is as before.
printf '%s\n' 'seconds	kind	black	mean	png' '1.0	splash	0	0,0,0	-' '1.1	light	0	0,0,0	-' '# E2E-GREETER-READY at 1.150' >"$work/old.tsv"
python3 "$ROOT/tests/e2e/check_handoff.py" "$work/old.tsv" >"$work/verdict"
check "an ADR 0040 watch still judged as before" test $? -eq 0
python3 "$ROOT/tests/e2e/check_handoff.py" --held "$work/old.tsv" >"$work/held"
check "but cannot say the frame was held to the desktop" test $? -eq 1
check "and says why" grep -q 'the password was never typed while the screen was watched' "$work/held"
python3 "$ROOT/tests/e2e/check_handoff.py" --held "$work/nonexistent.tsv" 2>/dev/null
check "a TSV that cannot be read is 2, never a pass" test $? -eq 2

# ADR 0310, Greptile on #367: the Enter keys sent again and again for
# Ventoy's menu stop once the runner asks (QMP_TYPE_STOP_FILE), and the ack
# says no key is still on its way, so the runner's own typing on tty2 is
# never cut by one. A stand-in monitor that writes down each key it gets.
cat >"$work/keys-monitor.py" <<'PY'
import json
import os
import socket
import sys
import time

path, keys, seconds = sys.argv[1], sys.argv[2], float(sys.argv[3])
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
end = time.time() + seconds
for line in stream:
    command = json.loads(line)
    if command.get("execute") == "send-key":
        with open(keys, "a", encoding="ascii") as k:
            k.write("%.3f\n" % time.time())
    elif command.get("execute") == "screendump":
        with open(command["arguments"]["filename"], "wb") as picture:
            picture.write(b"same")
    stream.write(json.dumps({"return": {}}) + "\n")
    stream.flush()
    if time.time() >= end:
        break
conn.close()
server.close()
os.unlink(path)
PY
rm -rf -- "$work/shots" "$work/qmp.sock" "$work/keys" "$work/stop" "$work/stop.ack"
: >"$work/serial.log"
python3 "$work/keys-monitor.py" "$work/qmp.sock" "$work/keys" 10 &
monitor_pid=$!
QMP_TYPE_TEXT='' QMP_TYPE_START=0 QMP_TYPE_EVERY=0.2 QMP_TYPE_STOP_FILE=$work/stop \
    timeout 30 python3 "$SHOTS" "$work/qmp.sock" "$work/shots" vm 0.05 "$work/serial.log" &
helper=$!
sleep 1.5
check "Ventoy keys: Enter is sent again and again before the stop" test "$(wc -l <"$work/keys" 2>/dev/null || echo 0)" -ge 3
: >"$work/stop"
for ((i = 0; i < 60; i++)); do [[ -e $work/stop.ack ]] && break; sleep 0.05; done
check "Ventoy keys: the stop is acknowledged" grep -qx stopped "$work/stop.ack"
acked=$(date +%s.%N)
sleep 1.5
check "Ventoy keys: no key is sent after the ack" python3 - "$work/keys" "$acked" <<'PY'
import sys
times = [float(l) for l in open(sys.argv[1], encoding="ascii")]
sys.exit(0 if all(t <= float(sys.argv[2]) for t in times) else 1)
PY
wait "$helper"
check "Ventoy keys: the helper still ends with the VM" test $? -eq 0
wait "$monitor_pid" 2>/dev/null
monitor_pid=
# The medium E2E hands the stop file to the helper and stops the keys on a
# line before it types the disk check.
# shellcheck disable=SC2016  # the strings searched for are code, not expansions
medium_stops_keys_first() { # medium_stops_keys_first FILE
    local f=$1 stop disks
    grep -qF 'QMP_TYPE_STOP_FILE=$WORK/keys-stop-$name' "$f" || return 1
    stop=$(grep -nF 'stop_keys "$name" "$shooter"' "$f" | head -n1 | cut -d: -f1)
    disks=$(grep -nF 'QMP_DIAG_MODE=disks' "$f" | head -n1 | cut -d: -f1)
    [[ -n $stop && -n $disks ]] && ((stop < disks))
}
check "the medium E2E stops the keys before the disk check" medium_stops_keys_first "$ROOT/tests/e2e/medium-x86_64.sh"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
