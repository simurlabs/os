#!/usr/bin/env python3
"""Take screenshots of a QEMU VM through its QMP socket while it runs.

Every INTERVAL seconds the screen is dumped as PNG; a frame identical to
the previous one is dropped, so what is kept is the screen each time it
changed (boot menu, kernel messages, consoles). Stops when the VM exits.

With LOG MARKER TEXT it also types: once MARKER appears in the serial log
LOG, TEXT and Enter are sent as key presses (the login screen test).

With LOG it also follows two kinds of lines in it, each once, in order:
"E2E-KEYS <keys>" types <keys> ({ret} {esc} {up} {down} {left} {right} {tab} {bksp} {del}
{space} for those keys, {super-e} for Super held with a letter, a digit
or one of those keys ({super-ret}, {super-space}), {super-shift-2} with Shift too,
{super-ctrl-w} and {super-ctrl-esc} with Ctrl (the shell's panels, ADR 0228): the desktop's
keys; {ctrl-d} for Ctrl alone with a letter, a digit or a named key (the Keys panel looks
SUPER+Ctrl+D up by it, ADR 0229); any other character as itself, capitals with Shift), and
"E2E-SHOT <name>" saves the
screen as <name>.png (the installer's screens, iso-live.sh); "E2E-LAYOUT
<us|de>" says which keyboard the guest reads keys with from then on (the
installer loads the one chosen at once), so the keys sent still type the
text asked for.

QMP_LAYOUT (us or de, default us) is the layout at the start, for every
kind of typing: the installed system reads keys with the keyboard chosen at
install, at its boot screen and on its login screen.

With LOG and QMP_TYPE_TEXT in the environment it also types that text and
Enter every QMP_TYPE_EVERY seconds (default 15), from QMP_TYPE_START seconds
(default 20) on, until QMP_TYPE_STOP appears in the log: a passphrase asked
at the boot screen, where nothing reaches the serial log to wait for.
QMP_TYPE_STOP_FILE (a path) stops them too, for a guest that writes nothing
to the serial log (a firmware boot, ADR 0310): once the file exists no key
is sent again, and PATH.ack is written. The keys are sent between two looks
at the file, never across one, so the runner that waits for the ack knows
no key is on its way, and can type into the guest itself.

With LOG and QMP_ONCE_KEYS in the environment it types those keys once:
when QMP_ONCE_MARKER appears in the log, or QMP_ONCE_AFTER seconds after
the start (default 10), whichever comes first. The ISO's own boot menu
(systemd-boot), where the test adds its parameters to the entry's line.

With LOG and QMP_WATCH (a TSV path) in the environment it also watches
the handoff from the boot screen to the login screen (ADR 0040): every
QMP_WATCH_EVERY seconds (default 0.1) the screen is taken as raw PPM and
sorted (check_handoff.py), one TSV line each, until QMP_WATCH_UNTIL
(default E2E-GREETER-READY) appears in the log; the screens where the
kind changes, and every black one, are kept as PREFIX-handoff-*.png.
check_handoff.py TSV judges it.

ADR 0041 watches on to the desktop: QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN,
QMP_WATCH_MARKS (comma-separated serial lines, such as E2E-GREETER-READY)
written into the TSV as they come, "# typed at SECONDS" once the password
(TEXT) is typed, QMP_WATCH_TAIL seconds (default 0) watched after the last
line, and QMP_WATCH_LIMIT seconds (default: none) after the last mark at
most when it never comes (none before the first mark). check_handoff.py
--held TSV judges it.

Usage: qmp_shots.py SOCKET OUT_DIR PREFIX [INTERVAL [LOG [MARKER TEXT]]]

QMP_TYPE_TEXT may be empty: Enter alone, again and again (Ventoy's menus).

With QMP_SHOT_ACKS (a directory the guest can read, such as the test's web
root) each E2E-SHOT also leaves a file <name> there once QEMU has written
the picture: a guest that waits for it changes the screen (another
console, the next program) only after the shot, never in it.
"""

import hashlib
import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_handoff import Watcher  # noqa: E402

MAX_FRAMES = 400
# The longest the loop waits between turns once nothing is watched
# (ADR 0401): a VM that powers off is seen within this.
IDLE_POLL = 1.0
# Characters TEXT may hold, as QEMU key codes.
QCODES = {c: c for c in "abcdefghijklmnopqrstuvwxyz0123456789"}
QCODES.update({"-": "minus", ".": "dot", " ": "spc", "_": None, "/": "slash", "=": "equal", ",": "comma"})
# Characters typed with Shift on a US keyboard.
SHIFTED = {":": "semicolon", ">": "dot"}
NAMED = {"ret": "ret", "esc": "esc", "up": "up", "down": "down", "left": "left", "right": "right", "tab": "tab", "bksp": "backspace", "end": "end", "space": "spc", "del": "delete"}
# German (de, de-latin1): the keys that type these characters there. Y and
# Z trade places; the rest of the letters and the digits are where US has
# them.
DE = {
    "y": ["z"], "z": ["y"], "Y": ["shift", "z"], "Z": ["shift", "y"],
    "-": ["slash"], "_": ["shift", "slash"], "/": ["shift", "7"], ":": ["shift", "dot"],
    "=": ["shift", "0"], ".": ["dot"], ",": ["comma"], " ": ["spc"],
}
LAYOUTS = ("us", "de")


def desktop_chord(rest: str) -> list:
    """The desktop's keys: "e" -> Super+E, "ret" -> Super+Enter,
    "shift-2" -> Super+Shift+2, "ctrl-w" -> Super+Ctrl+W (a panel's key),
    "ctrl-esc" -> Super+Ctrl+Escape. A letter, a digit or a named key, the
    way the guest's keys.lua binds them; [] for anything else."""
    mods = ["meta_l"]
    for mod in ("shift", "ctrl"):
        if rest.startswith(mod + "-") and len(rest) > len(mod) + 1:
            mods.append(mod)
            rest = rest[len(mod) + 1 :]
    if len(rest) == 1 and QCODES.get(rest) and rest.isalnum():
        return mods + [QCODES[rest]]
    if rest in NAMED:
        return mods + [NAMED[rest]]
    return []


def keys_of(spec: str, layout: str = "us") -> list:
    """{ret}Saman{tab} -> key chords (lists of qcodes, Shift for capitals)
    that type it on a guest reading keys with `layout`; unknown characters
    are skipped."""
    out, i = [], 0
    while i < len(spec):
        if spec[i] == "{" and "}" in spec[i:]:
            name = spec[i + 1 : spec.index("}", i)]
            if name in NAMED:
                out.append([NAMED[name]])
            elif name.startswith("super-"):
                chord = desktop_chord(name[len("super-") :])
                if chord:
                    out.append(chord)
            elif name.startswith("ctrl-"):
                chord = desktop_chord(name[len("ctrl-") :])
                if chord and len(chord) == 2:
                    out.append(["ctrl", chord[1]])
            i = spec.index("}", i) + 1
            continue
        c = spec[i]
        if layout == "de" and c in DE:
            out.append(DE[c])
            i += 1
            continue
        if c in SHIFTED:
            out.append(["shift", SHIFTED[c]])
            i += 1
            continue
        q = QCODES.get(c.lower()) if c.isupper() else QCODES.get(c)
        if q:
            out.append(["shift", q] if c.isupper() else [q])
        i += 1
    return out


def whole_lines(data: bytes) -> list:
    """The serial log's lines that are whole, stripped. The log is read
    while QEMU writes it: its last line may be cut, and is a line only once
    its newline is there (audit FLAKE-6: "E2E-SHOT installer-13-repair-doct"
    was read half written, ISO E2E run 48510689602)."""
    return [l.decode(errors="replace").strip() for l in data.split(b"\n")[:-1]]


def connect(path: str, wait: float = 60.0) -> socket.socket:
    end = time.time() + wait
    while True:
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(path)
            return s
        except OSError:
            if time.time() > end:
                raise
            time.sleep(0.2)


# The helper's clock. QMP_CLOCK=virtual (tests/qmp_shots_test.sh only, with
# a stand-in monitor that answers at once) makes time move only by the
# helper's own waits, never by the machine: a screen's time is then what the
# loop asked for, not how long a busy runner took to get to it (the handoff
# verdicts judge gaps of 0.75 s, which a runner running tests side by side
# can stretch). connect() waits on the real clock: the socket appears when it
# appears.
if os.environ.get("QMP_CLOCK") == "virtual":
    _virtual = [0.0]

    def clock() -> float:
        return _virtual[0]

    def pause(seconds: float) -> None:
        _virtual[0] += seconds
else:
    clock = time.time
    pause = time.sleep


def main() -> int:
    if len(sys.argv) not in (4, 5, 6, 8):
        print(__doc__, file=sys.stderr)
        return 2
    path, out, prefix = sys.argv[1:4]
    interval = float(sys.argv[4]) if len(sys.argv) >= 5 else 1.0
    typing = sys.argv[5:8] if len(sys.argv) == 8 else None
    if typing and any(QCODES.get(c) is None for c in typing[2]):
        print("qmp_shots: TEXT may only hold a-z, 0-9, '-', '.', ' '", file=sys.stderr)
        return 2
    layout = os.environ.get("QMP_LAYOUT", "us")
    if layout not in LAYOUTS:
        print(f"qmp_shots: QMP_LAYOUT is one of {LAYOUTS}", file=sys.stderr)
        return 2
    os.makedirs(out, exist_ok=True)
    try:
        s = connect(path)
    except OSError:
        return 0
    f = s.makefile("rw")

    def call(cmd: dict) -> dict:
        f.write(json.dumps(cmd) + "\n")
        f.flush()
        while True:
            line = f.readline()
            if not line:
                raise EOFError
            msg = json.loads(line)
            if "return" in msg or "error" in msg:
                return msg

    try:
        f.readline()  # greeting
        call({"execute": "qmp_capabilities"})
        last, n, t0 = None, 0, clock()
        tmp = os.path.join(out, f".{prefix}.tmp.png")
        typed = False
        done_lines = 0
        repeat = os.environ.get("QMP_TYPE_TEXT")
        repeat_start = float(os.environ.get("QMP_TYPE_START", "20"))
        repeat_every = float(os.environ.get("QMP_TYPE_EVERY", "15"))
        repeat_stop = os.environ.get("QMP_TYPE_STOP", "")
        repeat_stop_file = os.environ.get("QMP_TYPE_STOP_FILE", "")
        repeat_acked = False
        repeat_next = repeat_start
        once = os.environ.get("QMP_ONCE_KEYS")
        once_marker = os.environ.get("QMP_ONCE_MARKER", "")
        once_after = float(os.environ.get("QMP_ONCE_AFTER", "10"))
        log_path = sys.argv[5] if len(sys.argv) >= 6 else None
        acks = os.environ.get("QMP_SHOT_ACKS", "")
        watcher = None
        if os.environ.get("QMP_WATCH") and log_path:
            limit = os.environ.get("QMP_WATCH_LIMIT", "")
            watcher = Watcher(
                os.environ["QMP_WATCH"],
                out,
                prefix,
                log_path,
                os.environ.get("QMP_WATCH_UNTIL", "E2E-GREETER-READY"),
                float(os.environ.get("QMP_WATCH_EVERY", "0.1")),
                marks=[m for m in os.environ.get("QMP_WATCH_MARKS", "").split(",") if m],
                tail=float(os.environ.get("QMP_WATCH_TAIL", "0")),
                limit=float(limit) if limit else None,
            )
        next_frame = t0
        while True:
            if log_path:
                try:
                    with open(log_path, "rb") as lf:
                        lines = whole_lines(lf.read())
                except OSError:
                    lines = []
                # A marker can share its serial line with other output: take
                # it from wherever it starts.
                cmds = []
                for l in lines:
                    for m in ("E2E-KEYS ", "E2E-SHOT ", "E2E-LAYOUT "):
                        if m in l:
                            cmds.append(l[l.index(m) :])
                            break
                for l in cmds[done_lines:]:
                    if l.startswith("E2E-LAYOUT "):
                        asked = l[len("E2E-LAYOUT ") :].split()[0] if l[len("E2E-LAYOUT ") :].split() else ""
                        if asked in LAYOUTS:
                            layout = asked
                    elif l.startswith("E2E-KEYS "):
                        for chord in keys_of(l[len("E2E-KEYS ") :], layout):
                            call({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": k} for k in chord]}})
                            pause(0.08)
                    else:
                        name = "".join(c for c in l[len("E2E-SHOT ") :] if c.isalnum() or c in "-_")
                        r = call({"execute": "screendump", "arguments": {"filename": os.path.join(out, name + ".png"), "format": "png"}})
                        if acks and "return" in r:
                            with open(os.path.join(acks, name), "w", encoding="ascii") as ack:
                                ack.write("taken\n")
                    done_lines += 1
            if once and log_path:
                try:
                    with open(log_path, "rb") as lf:
                        seen = bool(once_marker) and once_marker.encode() in lf.read()
                except OSError:
                    seen = False
                if seen or clock() - t0 >= once_after:
                    pause(2)  # let the menu draw
                    for chord in keys_of(once, layout):
                        call({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": k} for k in chord]}})
                        pause(0.08)
                    once = None
            # Looked at on every turn, not only when a key is due: the runner
            # waits for the ack, and the keys before it are all sent.
            if repeat_stop_file and not repeat_acked and os.path.exists(repeat_stop_file):
                repeat = None
                with open(repeat_stop_file + ".ack", "w", encoding="ascii") as ack:
                    ack.write("stopped\n")
                repeat_acked = True
            if repeat is not None and log_path and clock() - t0 >= repeat_next:
                try:
                    with open(log_path, "rb") as lf:
                        stop = bool(repeat_stop) and repeat_stop.encode() in lf.read()
                except OSError:
                    stop = False
                if stop:
                    repeat = None
                else:
                    for chord in keys_of(repeat + "{ret}", layout):
                        call({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": k} for k in chord]}})
                        pause(0.08)
                    repeat_next += repeat_every
            if typing and not typed:
                log, marker, text = typing
                try:
                    with open(log, "rb") as lf:
                        seen = marker.encode() in lf.read()
                except OSError:
                    seen = False
                if seen:
                    if watcher is not None:
                        # The line that asked for the password is written
                        # before the wait and the keys, at its own time.
                        watcher.take_marks(clock() - t0)
                    pause(2)  # let the field take focus
                    for chord in keys_of(text + "{ret}", layout):
                        call({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": k} for k in chord]}})
                        pause(0.08)
                    typed = True
                    if watcher is not None:
                        # ADR 0041: from here to the desktop is the
                        # second span of the handoff.
                        watcher.note("typed", clock() - t0)
            watching = watcher is not None and not watcher.done
            if watching:
                watcher.tick(call, clock() - t0)
                watching = not watcher.done
            now = clock()
            if n >= MAX_FRAMES:
                if (not typing or typed) and not watching:
                    break
                # No more pictures, but still waiting to type: ask QEMU
                # something cheap, so its exit ends this loop (EOFError)
                # instead of a wait that outlives the VM (2026-12-03: the
                # install's 400th frame came before its reboot, and the
                # job hung until it was cancelled).
                call({"execute": "query-status"})
            elif now >= next_frame:
                next_frame = now + interval
                r = call({"execute": "screendump", "arguments": {"filename": tmp, "format": "png"}})
                if "return" in r and os.path.exists(tmp):
                    data = open(tmp, "rb").read()
                    h = hashlib.sha256(data).hexdigest()
                    if h != last:
                        n += 1
                        name = f"{prefix}-{n:03d}-{int(clock() - t0):04d}s.png"
                        os.replace(tmp, os.path.join(out, name))
                        last = h
            elif not watching:
                # Between pictures, ask QEMU something cheap, so its exit
                # ends this loop within IDLE_POLL (EOFError) and never
                # after a wait as long as the interval (ADR 0401: the login
                # bench's pictures are an hour apart, and its VM powers off
                # after the pressure step, long after the watch ended).
                call({"execute": "query-status"})
            if watching:
                pause(min(interval, watcher.every))
            elif n >= MAX_FRAMES:
                pause(min(interval, IDLE_POLL))
            else:
                # Never past the next picture (Greptile on #491: a 1.5 s
                # interval slept 1 s, then 1 s again, and took pictures
                # 2 s apart).
                pause(max(0.0, min(IDLE_POLL, next_frame - clock())))
    except (EOFError, OSError, ValueError):
        pass
    if watcher is not None:
        watcher.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
