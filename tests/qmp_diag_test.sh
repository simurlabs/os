#!/usr/bin/env bash
# ADR 0184: a live ISO that never came up from a USB stick is asked why
# before its VM is stopped. On main eec79cbd (ISO E2E run 49693248051, job
# 153091345418) the "files" stick of tests/e2e/medium-x86_64.sh showed
# Welcome with "The USB stick could not be verified", sent no DHCP request
# in 420 s, and the serial log held only the firmware's two lines: a
# firmware boot runs with the stick's own command line, no serial console.
#
# 1. tests/e2e/qmp_diag.py against a stand-in QEMU monitor: D on tty1 and a
#    screen of the details, Ctrl+Alt+F2, root logged in, the boot's
#    journal, the links and the medium check's word written to the serial
#    console between E2E-DIAG-BEGIN and E2E-DIAG-END, a screen of tty2;
#    with no monitor it ends at once with an error, never a hang.
# 2. The wiring: medium-x86_64.sh gives each VM a second QMP monitor and
#    asks only a VM whose live system never came up, before it is stopped,
#    and prints what the guest said.
# 3. The ADR: proposed, indexed, in the changelog.
#
# Writes only to a temporary directory.
# shellcheck disable=SC2016  # $ in the wiring checks is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
DIAG=$ROOT/tests/e2e/qmp_diag.py
MEDIUM=$ROOT/tests/e2e/medium-x86_64.sh
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0184-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
work=$(mktemp -d)
monitor_pid=
trap '[[ -n $monitor_pid ]] && kill "$monitor_pid" 2>/dev/null; rm -rf -- "$work"' EXIT

# The stand-in monitor: a greeting, an answer to each command, each
# command kept in a file; a screendump writes its picture. A PPM one is
# the next of SCREENS (black or light, comma-separated; light once they
# run out, or black for ever with SCREENS_THEN=black).
cat >"$work/monitor.py" <<'PY'
import json
import os
import socket
import sys

screens = [k for k in os.environ.get("SCREENS", "").split(",") if k]
then = os.environ.get("SCREENS_THEN", "light")


def ppm(kind):
    w, h = 64, 48
    px = b"\x00\x00\x00" if kind == "black" else b"\xf0\xf0\xf0"
    return b"P6\n%d %d\n255\n" % (w, h) + px * (w * h)


path, record = sys.argv[1], sys.argv[2]
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(path)
server.listen(1)
conn, _addr = server.accept()
stream = conn.makefile("rw")
stream.write(json.dumps({"QMP": {"version": {}, "capabilities": []}}) + "\n")
stream.flush()
with open(record, "w") as out:
    for line in stream:
        command = json.loads(line)
        out.write(json.dumps(command) + "\n")
        out.flush()
        if command.get("execute") == "screendump":
            with open(command["arguments"]["filename"], "wb") as picture:
                if command["arguments"].get("format") == "ppm":
                    picture.write(ppm(screens.pop(0) if screens else then))
                else:
                    picture.write(b"screen")
        stream.write(json.dumps({"return": {}}) + "\n")
        stream.flush()
PY

# What the keys sent after Ctrl+Alt+F2 type on a US keyboard, Enter a
# newline; every chord sent, on the first line.
cat >"$work/typed.py" <<'PY'
import json
import sys

NAMED = {"minus": "-", "dot": ".", "spc": " ", "slash": "/", "equal": "=", "comma": ",", "ret": "\n"}
SHIFT = {"dot": ">", "semicolon": ":"}
text, chords, tty2 = "", [], False
for line in open(sys.argv[1]):
    c = json.loads(line)
    if c.get("execute") != "send-key":
        continue
    keys = [k["data"] for k in c["arguments"]["keys"]]
    chords.append("+".join(keys))
    if not tty2:
        tty2 = keys == ["ctrl", "alt", "f2"]
        continue
    if keys[0] == "shift":
        k = keys[1]
        text += SHIFT.get(k, k.upper())
    elif len(keys) == 1:
        text += NAMED.get(keys[0], keys[0] if len(keys[0]) == 1 else "")
print("CHORDS " + " ".join(chords))
print(text, end="")
PY

# 1. qmp_diag.py.
ok "qmp_diag.py exists" test -f "$DIAG"
if [[ -f $DIAG ]]; then
    python3 "$work/monitor.py" "$work/qmp.sock" "$work/record" &
    monitor_pid=$!
    for _ in $(seq 50); do [[ -S $work/qmp.sock ]] && break; sleep 0.1; done
    QMP_DIAG_PAUSE=0 timeout 30 python3 "$DIAG" "$work/qmp.sock" "$work/shots" files
    rc=$?
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    ok "it ends 0 when the monitor answers" test "$rc" -eq 0
    python3 "$work/typed.py" "$work/record" >"$work/typed" 2>/dev/null
    first=$(sed -n 2p "$work/record")
    ok "D is the first key, on tty1" grep -q '"data": "d"' <<<"$first"
    ok "the details are a screen of their own" test -f "$work/shots/files-details.png"
    ok "it goes to tty2" grep -q 'ctrl+alt+f2' "$work/typed"
    ok "root logs in there" grep -qx 'root' "$work/typed"
    ok "the begin mark goes to the serial console" grep -qx 'echo E2E-DIAG-BEGIN >/dev/ttyS0' "$work/typed"
    ok "the boot's journal goes there" grep -qx 'journalctl -b --no-pager -o short-monotonic >/dev/ttyS0' "$work/typed"
    ok "the links go there" grep -qx 'networkctl --no-pager list >/dev/ttyS0' "$work/typed"
    ok "the medium check's word goes there" grep -qx 'cat /run/simurvan/medium /run/simurvan/medium-device >/dev/ttyS0' "$work/typed"
    ok "the end mark is last" test "$(tail -n 1 "$work/typed")" = 'echo E2E-DIAG-END >/dev/ttyS0'
    ok "tty2 is a screen of its own" test -f "$work/shots/files-tty2.png"
    ok "tty2's screen comes after the end mark" test "$(tail -n 1 "$work/record" | python3 -c 'import json,sys; print(json.load(sys.stdin)["execute"])')" = screendump
    # ADR 0310: a live system that came up is asked which disks it offers.
    python3 "$work/monitor.py" "$work/qmp2.sock" "$work/record2" &
    monitor_pid=$!
    for _ in $(seq 50); do [[ -S $work/qmp2.sock ]] && break; sleep 0.1; done
    QMP_DIAG_MODE=disks QMP_DIAG_PAUSE=0 timeout 30 python3 "$DIAG" "$work/qmp2.sock" "$work/shots" ventoy
    rc=$?
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    python3 "$work/typed.py" "$work/record2" >"$work/typed2" 2>/dev/null
    ok "disks mode ends 0 when the monitor answers" test "$rc" -eq 0
    ok "disks mode presses no D" bash -c "! grep -q '\"data\": \"d\"' <<<\"\$(sed -n 2p '$work/record2')\""
    ok "disks mode logs in on tty2 and asks the installer" grep -qx 'simurvan-installer --disks >/dev/ttyS0 2>/dev/ttyS0' "$work/typed2"
    ok "between its own marks" bash -c "grep -qx 'echo E2E-DISKS-BEGIN >/dev/ttyS0' '$work/typed2' && test \"\$(tail -n 1 '$work/typed2')\" = 'echo E2E-DISKS-END >/dev/ttyS0'"
    ok "disks mode leaves its own screen" test -f "$work/shots/ventoy-disks.png"
    # ADR 0319: nothing is typed while the boot screen still holds tty1
    # (Plymouth, its keyboard off): the screen is looked at until two in a
    # row are the installer's, and only then Ctrl+Alt+F2.
    SCREENS=black,black,light,black,black,light,light python3 "$work/monitor.py" "$work/qmp3.sock" "$work/record3" &
    monitor_pid=$!
    for _ in $(seq 50); do [[ -S $work/qmp3.sock ]] && break; sleep 0.1; done
    QMP_DIAG_MODE=disks QMP_DIAG_PAUSE=0 timeout 30 python3 "$DIAG" "$work/qmp3.sock" "$work/shots" iso-file
    rc=$?
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    ok "disks mode waits for the installer, then ends 0" test "$rc" -eq 0
    # Seven screens (black black light black black light light): the keys
    # come after the seventh look, and no look after the first key.
    ok "no key before the installer's two screens in a row" python3 -c '
import json, sys
cmds = [json.loads(l) for l in open(sys.argv[1])]
dumps = [i for i, c in enumerate(cmds) if c.get("execute") == "screendump" and c["arguments"].get("format") == "ppm"]
keys = [i for i, c in enumerate(cmds) if c.get("execute") == "send-key"]
sys.exit(0 if len(dumps) == 7 and keys and keys[0] > dumps[-1] else 1)
' "$work/record3"
    ok "the first key is Ctrl+Alt+F2" python3 -c '
import json, sys
cmds = [json.loads(l) for l in open(sys.argv[1])]
k = next(c for c in cmds if c.get("execute") == "send-key")
sys.exit(0 if [x["data"] for x in k["arguments"]["keys"]] == ["ctrl", "alt", "f2"] else 1)
' "$work/record3"
    SCREENS_THEN=black python3 "$work/monitor.py" "$work/qmp4.sock" "$work/record4" &
    monitor_pid=$!
    for _ in $(seq 50); do [[ -S $work/qmp4.sock ]] && break; sleep 0.1; done
    QMP_DIAG_WAIT=0.3 QMP_DIAG_MODE=disks QMP_DIAG_PAUSE=0 timeout 30 python3 "$DIAG" "$work/qmp4.sock" "$work/shots" image 2>"$work/err4"
    rc=$?
    wait "$monitor_pid" 2>/dev/null
    monitor_pid=
    ok "a boot screen that never goes: bounded, ends 0" test "$rc" -eq 0
    ok "and says so" grep -q 'did not take the screen' "$work/err4"
    ok "and asks anyway" grep -q '"ctrl"' "$work/record4"
    start=$SECONDS
    QMP_DIAG_PAUSE=0 timeout 30 python3 "$DIAG" "$work/none.sock" "$work/shots" none 2>/dev/null
    rc=$?
    ok "with no monitor it fails" test "$rc" -eq 1
    ok "at once, never a hang" test $((SECONDS - start)) -lt 15
fi

# 2. The wiring.
ok "each VM has a second QMP monitor" grep -qF -- '-qmp "unix:$sock,server,nowait" -qmp "unix:$diag,server,nowait"' "$MEDIUM"
ok "only a VM that never came up is asked, while it runs" grep -qF 'if ((!up)) && kill -0 "$qemu" 2>/dev/null; then' "$MEDIUM"
ok "it is asked through qmp_diag.py" grep -qF 'python3 "$HERE/qmp_diag.py" "$diag" "$WORK/shots" "$name" || true' "$MEDIUM"
ok "before the VM is stopped" python3 - "$MEDIUM" <<'PY'
import sys
s = open(sys.argv[1]).read()
sys.exit(0 if 0 <= s.find("qmp_diag.py") < s.find('kill "$qemu"') else 1)
PY
ok "what the guest said is printed" grep -qF "sed -n '/E2E-DIAG-BEGIN/,/E2E-DIAG-END/p'" "$MEDIUM"
ok "a VM that came up is asked which disks it offers (ADR 0310)" grep -qF 'QMP_DIAG_MODE=disks python3 "$HERE/qmp_diag.py" "$diag" "$WORK/shots" "$name" || true' "$MEDIUM"
ok "and the stick must be refused, the internal disk offered" grep -qF 'refused: the Simurvan ISO runs from this disk' "$MEDIUM"

# 3. The ADRs.
B=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0319-*.md" 2>/dev/null | sort | head -1)
ok "ADR 0319 exists" test -n "$B"
if [[ -n $B ]]; then
    ok "ADR 0319 is proposed" grep -q '^- Status: proposed' "$B"
    ok "ADR 0319 is indexed" grep -qF "[0319]($(basename "$B"))" "$ROOT/docs/adr/README.md"
fi
ok "the changelog names ADR 0319" grep -qF 'ADR 0319' "$ROOT/CHANGELOG.md"
ok "the ADR exists" test -n "$A"
if [[ -n $A ]]; then
    ok "it is proposed" grep -q '^- Status: proposed' "$A"
    ok "it is indexed" grep -qF "[0184]($(basename "$A"))" "$ROOT/docs/adr/README.md"
    ok "it names the run it comes from" grep -qF 49693248051 "$A"
fi
ok "the changelog names it" grep -qF 'ADR 0184' "$ROOT/CHANGELOG.md"

printf 'qmp_diag: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
