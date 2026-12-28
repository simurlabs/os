#!/usr/bin/env python3
"""Ask a live ISO that never came up why, through a QMP socket (ADR 0184).

medium-x86_64.sh boots a stick through the firmware: the kernel's command
line is the stick's own, so nothing of the live system reaches the serial
log. On main eec79cbd the "files" stick showed Welcome with "The USB stick
could not be verified" and sent no DHCP request in 420 s, and nothing said
why. Before the VM is stopped this:

  1. presses D on tty1 (the installer's details: the medium check's
     verdict) and saves the screen as PREFIX-details.png;
  2. goes to tty2 (Ctrl+Alt+F2), logs in as root (the live ISO's root has
     no password) and writes the boot's journal, the network's links and
     the medium check's verdict to the serial console, which QEMU keeps in
     the scenario's log;
  3. saves that screen as PREFIX-tty2.png.

Every step is best effort: a guest that does not answer still leaves the
VM to be stopped. A second QMP monitor of the same VM (-qmp twice) is
used, as qmp_shots.py holds the first.

With QMP_DIAG_MODE=disks (ADR 0310) it asks a live system that did come
up which disks the install would offer: no D, and on tty2 only
`simurvan-installer --disks` between E2E-DISKS-BEGIN and E2E-DISKS-END.
It types nothing until the installer has the screen (ADR 0319): the
live system is "up" at its first DHCP request, about ten seconds before
the boot screen hands over (ADR 0070), and until then Plymouth holds tty1
with its keyboard off (K_OFF), so Ctrl+Alt+F2 and every key after it went
nowhere (ISO E2E on main bc78e1f1, run 51667357024: no E2E-DISKS-BEGIN on
any stick). It looks at the screen every second (check_handoff.kind_of)
until two screens in a row are neither the boot screen nor its night nor
black, for at most QMP_DIAG_WAIT seconds (150: the boot screen's own
watch hands over at 120), and says on stderr when that never came.

On tty2 (ADR 0361) it types the login only once tty2 shows its prompt,
and the first command only once root's shell has answered: tty2's getty
starts only when the console is switched there, and agetty throws away
what was typed before its prompt (main e23159d2, run 52334506574: "root"
lost, the begin mark typed as the login name). It looks at the console
every second until two looks in a row show the same rows of text (two
at the prompt, and not the rows of the screen before the switch: the
installer wait's last look, or in the diagnosis one look just before;
then more rows once the login was answered), then presses Ctrl+L and
types no command until the screen is one row of text at the top, twice:
root's shell cleared it to its prompt, which a Password: prompt never
does. Each wait is at most QMP_TTY_WAIT seconds (60); when one never
ends it says so on stderr and types anyway.

Usage: qmp_diag.py SOCKET OUT_DIR PREFIX
QMP_DIAG_PAUSE scales every wait (default 1; the tests use 0).
"""

import json
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_handoff import kind_of, read_ppm  # noqa: E402
from qmp_shots import keys_of  # noqa: E402

# Screens that are still the boot (ADR 0070): the Simurgh (and its field),
# its night, black, and the standard VGA's mode-set stripes.
BOOT_KINDS = ("splash", "field", "night", "black", "modeset")


def installer_up(kinds: list) -> bool:
    """The installer has the screen (ADR 0319): the last two screens, in
    order, are neither the boot screen nor its night nor black. One alone
    could be a torn frame as the driver takes the screen."""
    return len(kinds) >= 2 and all(k not in BOOT_KINDS for k in kinds[-2:])


def wait_installer(call, tmp: str, limit: float, every: float = 1.0, clock=time.monotonic, sleep=time.sleep) -> list:
    """Looks at the screen every `every` seconds until installer_up, for at
    most `limit` seconds; returns the kinds seen. A screen that cannot be
    read is left out: only screens seen decide."""
    kinds = []
    end = clock() + limit
    while True:
        r = call({"execute": "screendump", "arguments": {"filename": tmp, "format": "ppm"}})
        if "return" in r:
            try:
                with open(tmp, "rb") as f:
                    w, h, rgb = read_ppm(f.read())
                kinds.append(kind_of(w, h, rgb)[0])
            except (OSError, ValueError):
                pass
        if installer_up(kinds) or clock() >= end:
            return kinds
        sleep(every)

# A text console's cell is 16 pixels high (the live ISO's console font,
# at every size the medium E2E boots).
CELL = 16


def text_rows(width: int, height: int, rgb: bytes) -> tuple:
    """Which rows of a text console hold text (ADR 0361): rows of CELL
    pixels with a pixel far from the screen's commonest colour, its
    background, in order. A blank console has none; tty2 at its login
    prompt has two (its issue line and the prompt)."""
    counts = {}
    for y in range(0, height, 4):
        for x in range(0, width, 4):
            i = (y * width + x) * 3
            c = rgb[i : i + 3]
            counts[c] = counts.get(c, 0) + 1
    if not counts:
        return ()
    bg = max(counts, key=counts.get)
    rows = set()
    for y in range(height):
        if y // CELL in rows:
            continue
        line = rgb[y * width * 3 : (y + 1) * width * 3]
        for x in range(width):
            i = x * 3
            if abs(line[i] - bg[0]) + abs(line[i + 1] - bg[1]) + abs(line[i + 2] - bg[2]) > 120:
                rows.add(y // CELL)
                break
    return tuple(sorted(rows))


def rows_of(path: str):
    """text_rows of a PPM screendump on disk, or None when unreadable."""
    try:
        with open(path, "rb") as f:
            return text_rows(*read_ppm(f.read()))
    except (OSError, ValueError):
        return None


def wait_rows(call, tmp: str, at_least: int, limit: float, every: float = 1.0, unlike=None, only=None, clock=time.monotonic, sleep=time.sleep) -> list:
    """Looks at the console every `every` seconds until rows_steady (two
    looks in a row show the same rows of text, at least `at_least` of
    them, and not the rows of `unlike`: the screen before the console was
    switched, which a look can still catch), for at most `limit` seconds;
    returns the rows seen (ADR 0361). A screen that cannot be read is left
    out. With `only`, the rows must be exactly those (a cleared screen:
    its prompt alone on the first row)."""
    seen = []
    end = clock() + limit
    while True:
        r = call({"execute": "screendump", "arguments": {"filename": tmp, "format": "ppm"}})
        if "return" in r:
            rows = rows_of(tmp)
            if rows is not None:
                seen.append(rows)
        if rows_steady(seen, at_least, unlike, only) or clock() >= end:
            return seen
        sleep(every)


def rows_steady(seen: list, at_least: int, unlike=None, only=None) -> bool:
    """The last two looks show the same rows of text, at least `at_least`,
    not those of `unlike` and, with `only`, exactly those: what was being
    written has been written, on the console looked for."""
    if len(seen) < 2 or seen[-1] != seen[-2] or len(seen[-1]) < at_least or seen[-1] == unlike:
        return False
    return only is None or seen[-1] == tuple(only)


# What is typed on tty2, one line each, every character one qmp_shots.py
# can type on a US keyboard (no pipes, no semicolons).
LINES = [
    "root",
    "echo E2E-DIAG-BEGIN >/dev/ttyS0",
    "journalctl -b --no-pager -o short-monotonic >/dev/ttyS0",
    "networkctl --no-pager list >/dev/ttyS0",
    "cat /run/simurvan/medium /run/simurvan/medium-device >/dev/ttyS0",
    "echo E2E-DIAG-END >/dev/ttyS0",
]


# QMP_DIAG_MODE=disks: what the disk screen would offer (ADR 0310).
DISK_LINES = [
    "root",
    "echo E2E-DISKS-BEGIN >/dev/ttyS0",
    "simurvan-installer --disks >/dev/ttyS0 2>/dev/ttyS0",
    "echo E2E-DISKS-END >/dev/ttyS0",
]


def plan(pause: float, mode: str = "diag") -> list:
    """The diagnosis as (QMP command or None, seconds to wait after)."""
    out = []
    lines = DISK_LINES if mode == "disks" else LINES

    def key(chord: list, wait: float = 0.05) -> None:
        out.append(({"execute": "send-key", "arguments": {"keys": [{"type": "qcode", "data": k} for k in chord]}}, wait * pause))

    def shot(name: str) -> None:
        out.append(({"execute": "screendump", "arguments": {"filename": name, "format": "png"}}, 0))

    if mode != "disks":
        key(["d"], 2)
        shot("details")
        # The screen before the switch (disks mode has the installer
        # wait's last look): a look just after it can still show it.
        out.append(({"await": "before"}, 0))
    key(["ctrl", "alt", "f2"], 1)
    # ADR 0361: tty2's getty starts only now, and agetty throws away what
    # was typed before its prompt: the login waits for the prompt, the
    # commands for root's shell.
    out.append(({"await": "prompt"}, 0))
    for i, line in enumerate(lines):
        for chord in keys_of(line):
            key(chord)
        # The journal and the disk list take their time.
        key(["ret"], 0 if i == 0 else 8 if "journalctl" in line or "--disks" in line else 1)
        if i == 0:
            # Something answered the login; then an answer only a shell
            # gives: Ctrl+L clears its screen to its prompt alone, at the
            # top. A Password: prompt never does.
            out.append(({"await": "answer"}, 0))
            key(["ctrl", "l"], 0)
            out.append(({"await": "shell"}, 0))
    shot("disks" if mode == "disks" else "tty2")
    return out


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    path, out, prefix = sys.argv[1:4]
    pause = float(os.environ.get("QMP_DIAG_PAUSE", "1"))
    mode = os.environ.get("QMP_DIAG_MODE", "diag")
    os.makedirs(out, exist_ok=True)
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(10)
        s.connect(path)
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

        f.readline()  # greeting
        call({"execute": "qmp_capabilities"})
        if mode == "disks":
            wait = float(os.environ.get("QMP_DIAG_WAIT", "150"))
            kinds = wait_installer(call, os.path.join(out, f"{prefix}-wait.ppm"), wait, every=1.0 if pause else 0.01)
            if not installer_up(kinds):
                last = kinds[-1] if kinds else "none read"
                print(f"qmp_diag: the installer did not take the screen in {wait:g} s (last screen: {last}); asking anyway", file=sys.stderr)
        tty_wait = float(os.environ.get("QMP_TTY_WAIT", str(60 * pause)))
        every = 1.0 if pause else 0.01
        tty = os.path.join(out, f"{prefix}-tty.ppm")
        # The screen before Ctrl+Alt+F2 (the installer's, last looked at
        # by wait_installer): a look just after the switch can still show
        # it, and its text is not tty2's prompt.
        before = rows_of(os.path.join(out, f"{prefix}-wait.ppm")) if mode == "disks" else None  # diag: its own look
        prompt_rows = 2
        for cmd, wait in plan(pause, mode):
            if "await" in cmd:
                if cmd["await"] == "before":
                    r = call({"execute": "screendump", "arguments": {"filename": tty, "format": "ppm"}})
                    before = rows_of(tty) if "return" in r else None
                elif cmd["await"] == "prompt":
                    seen = wait_rows(call, tty, 2, tty_wait, every, unlike=before)
                    if rows_steady(seen, 2, before):
                        prompt_rows = len(seen[-1])
                    else:
                        print(f"qmp_diag: tty2 showed no login prompt in {tty_wait:g} s (rows of text: {[len(r) for r in seen[-3:]]}); typing anyway", file=sys.stderr)
                elif cmd["await"] == "answer":
                    wait_rows(call, tty, prompt_rows + 1, tty_wait, every)
                else:
                    seen = wait_rows(call, tty, 1, tty_wait, every, only=(0,))
                    if not rows_steady(seen, 1, only=(0,)):
                        print(f"qmp_diag: root's shell did not answer on tty2 in {tty_wait:g} s (rows of text: {[len(r) for r in seen[-3:]]}); typing anyway", file=sys.stderr)
                continue
            if cmd["execute"] == "screendump":
                name = cmd["arguments"]["filename"]
                cmd = {**cmd, "arguments": {**cmd["arguments"], "filename": os.path.join(out, f"{prefix}-{name}.png")}}
            call(cmd)
            if wait:
                time.sleep(wait)
    except (OSError, EOFError, ValueError) as e:
        print(f"qmp_diag: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
