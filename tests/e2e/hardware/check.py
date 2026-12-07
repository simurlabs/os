#!/usr/bin/env python3
"""The hardware harness's verdict (ADR 0068 decision 7): what the guest
says against what its machine file claims and expects.

    check.py MACHINE_FILE FACTS_DIR [--identity-only]

FACTS_DIR is what the guest wrote (hardware-guest.sh; facts.sh for the
identity): one PASS or FAIL line per check, exit 1 on any FAIL.

Two kinds of check, said apart so a red run says whose fault it is:

* `claim`: the VM is the machine it claims to be (its DMI strings, its
  CPU, its PCI functions, its ACPI ids, a battery or none). A claim that
  fails is the harness's own fault, not Simurvan's: what follows it would
  test the wrong machine.
* `plan`: what Simurvan decided on it: the rows of the install's record
  (hardware-plan.json) with their evidence, status and packages; the
  packages installed, or queued for the first boot with a network and not
  installed; the rows' services enabled; doctor's `hardware` check word
  for word; and the installed system reading the same machine at boot to
  the same plan, with nothing new to record.

It never asserts that a driver drives a device: no device is behind a
claimed id.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import machine  # noqa: E402  (the harness's own module, beside this file)

# The installed system's record (ADR 0042) keeps this format (ADR 0068
# decision 2: what it adds are keys every reader ignores).
RECORD_FORMAT = 4


class Verdict:
    def __init__(self) -> None:
        self.failed = 0
        self.lines: list[str] = []

    def check(self, kind: str, ok: bool, what: str, detail: str = "") -> bool:
        line = f"{'PASS' if ok else 'FAIL'} {kind}: {what}"
        if not ok and detail:
            line += f"\n    {detail}"
        self.lines.append(line)
        self.failed += not ok
        return ok


def read(d: Path, name: str) -> str | None:
    try:
        return (d / name).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None


def cpuinfo_first(text: str) -> dict[str, str]:
    """The first processor's block of /proc/cpuinfo, key to value."""
    out: dict[str, str] = {}
    for line in text.splitlines():
        if not line.strip():
            if out:
                break
            continue
        k, sep, v = line.partition(":")
        if sep:
            out.setdefault(k.strip(), v.strip())
    return out


def claims(m: machine.Machine, d: Path, v: Verdict) -> None:
    dmi_text = read(d, "dmi.txt")
    have = dict(l.split("\t", 1) for l in (dmi_text or "").splitlines() if "\t" in l)
    for f, want in m.dmi.items():
        got = have.get(f)
        v.check("claim", got == want, f"dmi {f}={want}", f"the guest reads {got!r}")

    info = cpuinfo_first(read(d, "cpuinfo.txt") or "")
    if m.cpu is None:
        flags = info.get("flags", "").split()
        v.check("claim", "hypervisor" in flags, "no CPU claimed: the guest's CPU says hypervisor (QEMU's own)",
                f"flags: {' '.join(flags)[:200]}")
    else:
        c = m.cpu
        for key, want in (("vendor_id", c.vendor), ("cpu family", str(c.family)), ("model", str(c.model)),
                          ("stepping", str(c.stepping)), ("model name", c.model_id)):
            got = info.get(key)
            v.check("claim", got == want, f"cpu {key}: {want}", f"the guest reads {got!r}")
        flags = info.get("flags", "").split()
        v.check("claim", ("hypervisor" in flags) == c.hypervisor,
                f"cpu {'says' if c.hypervisor else 'does not say'} hypervisor",
                f"flags: {' '.join(flags)[:200]}")

    pci: dict[str, list[str]] = {}
    for line in (read(d, "pci.txt") or "").splitlines():
        w = line.split()
        if len(w) == 7:
            pci[w[0]] = w[1:]
    v.check("claim", bool(pci), "the guest's PCI bus is read", "pci.txt is empty or missing")
    for p in m.pci:
        want = [f"0x{p.vendor:04x}", f"0x{p.device:04x}", f"0x{p.pci_class:06x}",
                f"0x{p.subsystem_vendor:04x}", f"0x{p.subsystem_device:04x}"]
        got = pci.get(p.slot)
        v.check("claim", got is not None and got[:5] == want,
                f"pci {p.slot} [{p.ids()}] class {p.pci_class:06x} subsystem {p.subsystem_vendor:04x}:{p.subsystem_device:04x}",
                f"the guest has {' '.join(got) if got else 'no such function'}")

    hids = set((read(d, "acpi.txt") or "").split())
    v.check("claim", bool(hids), "the guest's ACPI devices are read", "acpi.txt is empty or missing")
    for h in m.acpi:
        v.check("claim", h in hids, f"acpi {h}", "no ACPI device with that hardware id")

    batteries = []
    for line in (read(d, "power.txt") or "").splitlines():
        w = line.split("\t")
        if len(w) == 5 and w[1] == "Battery" and w[2] != "Device":
            batteries.append(w[0])
    if m.battery:
        v.check("claim", bool(batteries), "a system battery", "no power_supply of type Battery")
    else:
        v.check("claim", not batteries, "no system battery", f"the guest has {', '.join(batteries)}")


def block(doctor: str, check_id: str) -> list[str]:
    """One check's lines of `simurvan doctor`: its own line and the lines
    under it (details, hint), up to the next check."""
    out: list[str] = []
    for line in doctor.splitlines():
        if line.startswith("["):
            if out:
                break
            if line[7:].split(" ", 1)[0] == check_id:
                out.append(line.rstrip())
        elif out:
            if not line.strip():
                break
            out.append(line.rstrip())
    return out


def plan(m: machine.Machine, d: Path, v: Verdict) -> None:
    text = read(d, "hardware-plan.json")
    try:
        rec = json.loads(text) if text is not None else None
    except json.JSONDecodeError as e:
        rec = None
        v.check("plan", False, "the install's record parses", str(e))
    if not isinstance(rec, dict):
        v.check("plan", False, "the install's record is on the installed system", "no hardware-plan.json")
        return
    v.check("plan", rec.get("format") == RECORD_FORMAT, f"the record's format is {RECORD_FORMAT}",
            f"format {rec.get('format')!r}")
    rows = {r.get("row"): r for r in rec.get("rows", []) if isinstance(r, dict)}
    got_ids = [r.get("row") for r in rec.get("rows", []) if isinstance(r, dict)]
    want_ids = [r.id for r in m.rows]
    v.check("plan", got_ids == want_ids, f"the rows that fired: {', '.join(want_ids) or 'none'}",
            f"the record has {', '.join(map(str, got_ids)) or 'none'}")

    installed = set((read(d, "pacman.txt") or "").split())
    enabled = set((read(d, "enabled.txt") or "").split())
    later = set(rec.get("later", []))
    for e in m.rows:
        r = rows.get(e.id)
        if r is None:
            continue
        v.check("plan", r.get("because") == list(e.because),
                f"{e.id} because {', '.join(e.because)}", f"the record says {r.get('because')!r}")
        v.check("plan", (r.get("status"), r.get("later")) == (e.status, e.later),
                f"{e.id} is {e.status}{', left for the first boot with a network' if e.later else ''}",
                f"the record says {r.get('status')!r}, later {r.get('later')!r}, why {r.get('why')!r}")
        v.check("plan", sorted(r.get("packages", [])) == sorted(e.packages),
                f"{e.id} gives {', '.join(e.packages) or 'no package'}", f"the record says {r.get('packages')!r}")
        v.check("plan", sorted(r.get("services", [])) == sorted(e.services),
                f"{e.id} enables {', '.join(e.services) or 'no service'}", f"the record says {r.get('services')!r}")
        for p in e.packages:
            if e.status == "applied":
                v.check("plan", p in installed, f"{p} is installed ({e.id})", "not in pacman's database")
            elif e.later:
                v.check("plan", p not in installed and p in later,
                        f"{p} is queued for the first boot with a network, not installed ({e.id})",
                        f"installed: {p in installed}; in the record's later list: {p in later}")
        if e.status == "applied":
            for s in e.services:
                v.check("plan", s in enabled, f"{s} is enabled ({e.id})", "not among the enabled units")

    doc = read(d, "doctor.txt")
    got = block(doc or "", "hardware")
    v.check("plan", got == list(m.doctor), "doctor's hardware check says, word for word:\n    "
            + "\n    ".join(m.doctor),
            "doctor says:\n    " + ("\n    ".join(got) if got else "(no hardware check in its output)"))

    # The installed system reads the same machine at boot (ADR 0046) and
    # makes the same plan: the same rows, for the same reasons.
    ptext = read(d, "plan.json")
    try:
        now = json.loads(ptext) if ptext else {}
    except json.JSONDecodeError:
        now = {}
    fired = [(f.get("row"), f.get("because")) for f in now.get("fired", []) if isinstance(f, dict)]
    recorded = [(r.get("row"), r.get("because")) for r in rec.get("rows", []) if isinstance(r, dict)]
    v.check("plan", bool(ptext) and fired == recorded,
            "the installed system reads the same plan at boot (simurvan hardware plan)",
            f"now {fired!r}, at install {recorded!r}")
    hc = (read(d, "hardware-check.txt") or "").strip()
    v.check("plan", hc == "no new hardware since the install",
            "the boot's check finds nothing new (simurvan hardware check)", f"it says {hc!r}")


def run(m: machine.Machine, d: Path, identity_only: bool = False) -> Verdict:
    v = Verdict()
    claims(m, d, v)
    if not identity_only:
        plan(m, d, v)
    return v


def main(argv: list[str]) -> int:
    args = [a for a in argv[1:] if a != "--identity-only"]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        m = machine.load(args[0])
    except machine.Invalid as e:
        print(e, file=sys.stderr)
        return 1
    v = run(m, Path(args[1]), identity_only="--identity-only" in argv)
    print("\n".join(v.lines))
    claim_fails = sum(1 for l in v.lines if l.startswith("FAIL claim"))
    if claim_fails:
        print(f"{m.name}: {claim_fails} claim(s) did not reach the guest: the harness, not Simurvan, is wrong here")
    print(f"{m.name}: {'PASS' if not v.failed else 'FAIL'} ({len(v.lines) - v.failed} passed, {v.failed} failed)")
    return 1 if v.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
