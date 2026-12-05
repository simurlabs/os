#!/usr/bin/env python3
"""The install's time against its budget (ADR 0051).

What is held to the budget is what a person waits after confirming the
install: the installer's own monotonic count from the confirmed plan to the
installed mark, plus letting go of the disk (the last sync, the unmount),
the `waited` line of /run/simurvan/install-times.tsv
(crates/simurvan-install-core/src/timing.rs). The live system prints that
file as E2E-TIMES lines (tests/e2e/live-lib.sh, e2e_times); the serial log
is read here.

  install_budget.py check NAME SERIAL.log OUT_DIR [EVENTS.jsonl]
      The last run's E2E-TIMES lines from SERIAL.log, written to
      OUT_DIR/install-times.tsv, checked against BUDGETS[NAME]. With
      EVENTS.jsonl (the installer's events over virtio-serial, ADR 0027),
      the `total` line must agree with the `installed` event's time within
      AGREE_S: two channels of one clock. Exit 0 within the budget, 3 over
      it, 2 when the times are missing, malformed or disagree.
  install_budget.py seconds TIMES.tsv
      The `waited` seconds rounded up to a whole second (for the speed
      summary), or nothing.

Every line it prints is about the run; it never changes a file but
OUT_DIR/install-times.tsv.
"""
import json
import math
import sys

# The budgets, in seconds of `waited` (ADR 0051). Each is the job's
# configuration's own: lowering one needs three runs that hold the lower
# number; raising one needs the measure that made it necessary, in a new
# ADR or a dated amendment of 0051.
#
# install: the ISO E2E install job (KVM, 4 vCPUs on a 4-core runner, the
#   ISO as a SATA DVD read from the runner's disk, a virtio disk). The
#   target itself (an offline install in at most 90 s on a typical modern
#   machine): 40 runs on 2 vCPUs took 44.5 to 78.1 s of steps; the job's
#   VM has at least the processors, memory and disk of that measure, never
#   fewer.
# dualboot: the encrypted install beside Windows from a USB 2 stick read
#   at 30 MB/s, 2 vCPUs, 2 GiB: the slow end. 94.5 to 117.6 s over its
#   last 10 runs; 150 s is about 1.28 times the slowest.
BUDGETS = {"install": 90, "dualboot": 150}
# The target the budgets serve (ADR 0051).
TARGET_S = 90
# How far `total` (install-times.tsv) and the `installed` event may differ:
# one clock started a few milliseconds apart, read by two channels.
AGREE_S = 2.0
HEADER = "# simurvan install-times 1:"
MARK = "E2E-TIMES "


def last_block(serial_text):
    """The E2E-TIMES lines of the last install run in a serial log: the
    lines from the last header on (a run prints its file whole)."""
    lines = []
    for raw in serial_text.splitlines():
        raw = raw.replace("\r", "")
        i = raw.find(MARK)
        if i < 0:
            continue
        line = raw[i + len(MARK):]
        if line.startswith(HEADER) or line.startswith("# missing"):
            lines = []
        lines.append(line)
    return lines


def parse(lines):
    """{'cpus': n, 'steps': [(n, name, s)], 'total': s, 'release': s,
    'waited': s}; raises ValueError on a file that is not format 1."""
    if not lines or not lines[0].startswith(HEADER):
        raise ValueError(lines[0] if lines else "no E2E-TIMES lines")
    out = {"cpus": None, "steps": [], "total": None, "release": None, "waited": None}
    for line in lines[1:]:
        parts = line.split("\t")
        kind = parts[0]
        if kind == "cpus" and len(parts) == 2:
            out["cpus"] = int(parts[1])
        elif kind == "step" and len(parts) == 4:
            out["steps"].append((int(parts[1]), parts[2], float(parts[3])))
        elif kind in ("total", "release", "waited") and len(parts) == 2:
            out[kind] = float(parts[1])
        else:
            raise ValueError(f"not a line of install-times.tsv: {line!r}")
    return out


def installed_ms(events_path):
    """The `installed` event's time (ms) of the last run in EVENTS.jsonl,
    or None."""
    try:
        raw = open(events_path, encoding="utf-8", errors="replace").read()
    except OSError:
        return None
    found = None
    for line in raw.splitlines():
        line = line.strip().strip("\x00")
        if not line:
            continue
        try:
            ev = json.loads(line)
        except json.JSONDecodeError:
            continue
        if ev.get("seq") == 1:
            found = None
        if ev.get("event") == "installed":
            found = ev.get("ms")
    return found


def check(name, serial, out_dir, events=None):
    """(exit code, lines to print)."""
    if name not in BUDGETS:
        return 2, [f"install budget: no budget named {name!r} ({', '.join(sorted(BUDGETS))})"]
    budget = BUDGETS[name]
    try:
        text = open(serial, encoding="utf-8", errors="replace").read()
    except OSError as e:
        return 2, [f"FAIL install budget ({name}): {e}"]
    lines = last_block(text)
    try:
        t = parse(lines)
    except ValueError as e:
        return 2, [f"FAIL install budget ({name}): the installer's times are not there: {e}"]
    with open(f"{out_dir}/install-times.tsv", "w") as f:
        f.write("\n".join(lines) + "\n")
    if t["waited"] is None or t["total"] is None:
        return 2, [f"FAIL install budget ({name}): no total or waited line (the install did not finish)"]
    say = []
    if events is not None:
        ms = installed_ms(events)
        if ms is None:
            return 2, [f"FAIL install budget ({name}): no installed event in {events}"]
        if abs(ms / 1000 - t["total"]) > AGREE_S:
            return 2, [f"FAIL install budget ({name}): the installer's times say {t['total']:.1f} s, "
                       f"its installed event {ms / 1000:.1f} s (more than {AGREE_S} s apart)"]
        say.append(f"install budget ({name}): total {t['total']:.1f} s agrees with the installed event ({ms / 1000:.1f} s)")
    steps = sum(s for _, _, s in t["steps"])
    slowest = sorted(t["steps"], key=lambda r: -r[2])[:3]
    say.append(f"install budget ({name}): {len(t['steps'])} steps {steps:.1f} s, install {t['total']:.1f} s, "
               f"letting go of the disk {t['release']:.1f} s, waited {t['waited']:.1f} s on {t['cpus']} processors; "
               f"slowest: " + ", ".join(f"[{n}] {nm} {s:.1f} s" for n, nm, s in slowest))
    if t["waited"] > budget:
        say.append(f"FAIL install budget ({name}): waited {t['waited']:.1f} s, over its budget of {budget} s (ADR 0051)")
        return 3, say
    say.append(f"PASS install budget ({name}): waited {t['waited']:.1f} s, within {budget} s (ADR 0051)")
    return 0, say


def seconds(path):
    """The `waited` seconds rounded up, or None."""
    try:
        t = parse(open(path, encoding="utf-8").read().splitlines())
    except (OSError, ValueError):
        return None
    return None if t["waited"] is None else math.ceil(t["waited"])


def main(argv):
    if len(argv) >= 2 and argv[1] == "seconds" and len(argv) == 3:
        s = seconds(argv[2])
        if s is not None:
            print(s)
        return 0
    if len(argv) in (5, 6) and argv[1] == "check":
        rc, lines = check(argv[2], argv[3], argv[4], argv[5] if len(argv) == 6 else None)
        for line in lines:
            print(line)
        return rc
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
