#!/usr/bin/env python3
"""The hardware harness's verdict (ADR 0068 decision 7): what the guest
says against what its machine file claims and expects.

    check.py MACHINE_FILE RESULTS_DIR
    check.py --identity-only MACHINE_FILE FACTS_DIR

RESULTS_DIR is what the guest sent back (hardware-x86_64.sh unpacks it):
live/, what the live ISO read before the install decided
(hardware-live.sh), and installed/, what the installed system is and
decided at its first boot (hardware-guest.sh). --identity-only checks one
directory of facts.sh's files for the claims alone (a bare boot of the
claimed machine, no install). One PASS or FAIL line per check; exit 1 on
any FAIL, 2 on wrong arguments.

Two kinds of check, said apart so a red run says whose fault it is:

* `claim`: the VM is the machine it claims to be (its DMI strings, its
  CPU, its PCI functions, its ACPI ids, a battery or none). A claim that
  fails is the harness's own fault, not Simurvan's: what follows it would
  test the wrong machine.
* `plan`: what Simurvan decided on it: the rows of the install's record
  (hardware-plan.json) with their evidence, status and packages; the
  packages installed, or queued for the first boot with a network and not
  installed; the rows' services enabled; doctor's `hardware` check word
  for word; the desktop's notice (hardware-notice) word for word; and the installed system reading the same machine at boot to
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

    def check(self, kind: str, ok: bool, what: str, detail: str = "", where: str = "") -> bool:
        line = f"{'PASS' if ok else 'FAIL'} {kind}: {where}{what}"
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


def claims(m: machine.Machine, d: Path, v: Verdict, where: str = "") -> None:
    """The VM is the machine it claims to be, as `d`'s facts say; `where`
    names whose facts they are (`live: `, `installed: `)."""

    def c(ok: bool, what: str, detail: str = "") -> bool:
        return v.check("claim", ok, what, detail, where)

    dmi_text = read(d, "dmi.txt")
    have = dict(l.split("\t", 1) for l in (dmi_text or "").splitlines() if "\t" in l)
    for f, want in m.dmi.items():
        got = have.get(f)
        c(got == want, f"dmi {f}={want}", f"the guest reads {got!r}")

    info = cpuinfo_first(read(d, "cpuinfo.txt") or "")
    if m.cpu is None:
        flags = info.get("flags", "").split()
        c("hypervisor" in flags, "no CPU claimed: the guest's CPU says hypervisor (QEMU's own)",
          f"flags: {' '.join(flags)[:200]}")
    else:
        cpu = m.cpu
        for key, want in (("vendor_id", cpu.vendor), ("cpu family", str(cpu.family)), ("model", str(cpu.model)),
                          ("stepping", str(cpu.stepping)), ("model name", cpu.model_id)):
            got = info.get(key)
            c(got == want, f"cpu {key}: {want}", f"the guest reads {got!r}")
        flags = info.get("flags", "").split()
        c(("hypervisor" in flags) == cpu.hypervisor,
          f"cpu {'says' if cpu.hypervisor else 'does not say'} hypervisor",
          f"flags: {' '.join(flags)[:200]}")

    pci: dict[str, list[str]] = {}
    for line in (read(d, "pci.txt") or "").splitlines():
        w = line.split()
        if len(w) == 7:
            pci[w[0]] = w[1:]
    c(bool(pci), "the guest's PCI bus is read", "pci.txt is empty or missing")
    for p in m.pci:
        want = [f"0x{p.vendor:04x}", f"0x{p.device:04x}", f"0x{p.pci_class:06x}",
                f"0x{p.subsystem_vendor:04x}", f"0x{p.subsystem_device:04x}"]
        got = pci.get(p.slot)
        c(got is not None and got[:5] == want,
          f"pci {p.slot} [{p.ids()}] class {p.pci_class:06x} subsystem {p.subsystem_vendor:04x}:{p.subsystem_device:04x}",
          f"the guest has {' '.join(got) if got else 'no such function'}")

    hids = set((read(d, "acpi.txt") or "").split())
    c(bool(hids), "the guest's ACPI devices are read", "acpi.txt is empty or missing")
    for h in m.acpi:
        c(h in hids, f"acpi {h}", "no ACPI device with that hardware id")

    batteries = []
    for line in (read(d, "power.txt") or "").splitlines():
        w = line.split("\t")
        if len(w) == 5 and w[1] == "Battery" and w[2] != "Device":
            batteries.append(w[0])
    if m.battery:
        c(bool(batteries), "a system battery", "no power_supply of type Battery")
    else:
        c(not batteries, "no system battery", f"the guest has {', '.join(batteries)}")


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

    fallback = rec.get("fallback") or []
    v.check("plan", not fallback, "the install did not fall back to the base set",
            f"it fell back: {fallback!r}")

    installed = set((read(d, "pacman.txt") or "").split())
    enabled = set((read(d, "enabled.txt") or "").split())
    later = set(rec.get("later", []))
    waits = any(e.later for e in m.rows)
    v.check("plan", ("simurvan-hardware-later.timer" in enabled) == waits,
            f"simurvan-hardware-later.timer is {'enabled: a row waits' if waits else 'not enabled: no row waits'}",
            "enabled.txt says otherwise")
    state = (read(d, "later-state.txt") or "").strip()
    if waits:
        status = dict(l.split("=", 1) for l in state.splitlines() if "=" in l).get("status")
        v.check("plan", status == "waiting-network",
                "simurvan-hardware-later, run with no network, keeps the rows waiting (status=waiting-network)",
                f"its state: {state!r}")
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

    # The desktop's word (hardware-notice, run once by hardware-guest.sh):
    # each notification it shows, or none.
    ntext = read(d, "notice.txt")
    got_n = [l.rstrip() for l in (ntext or "").splitlines() if l.strip()]
    v.check("plan", ntext is not None and got_n == list(m.notice),
            "the desktop's notice says, word for word:\n    " + ("\n    ".join(m.notice) or "(nothing)"),
            "it says:\n    " + ("\n    ".join(got_n) if got_n else
                                 "(nothing)" if ntext is not None else "(it was not run: no notice.txt)"))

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
    """The verdict on `d`: a results directory (live/ and installed/), or
    with `identity_only` one directory of facts."""
    v = Verdict()
    if identity_only:
        claims(m, d, v)
        return v
    for part in ("live", "installed"):
        if not v.check("claim" if part == "live" else "plan", (d / part).is_dir(),
                       f"the {part} system's facts came back", f"no {d / part}"):
            continue
        claims(m, d / part, v, f"{part}: ")
    if (d / "installed").is_dir():
        plan(m, d / "installed", v)
    return v


def main(argv: list[str]) -> int:
    args = argv[1:]
    identity_only = bool(args) and args[0] == "--identity-only"
    if identity_only:
        args = args[1:]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        m = machine.load(args[0])
    except machine.Invalid as e:
        print(e, file=sys.stderr)
        return 1
    v = run(m, Path(args[1]), identity_only)
    print("\n".join(v.lines))
    claim_fails = sum(1 for l in v.lines if l.startswith("FAIL claim"))
    if claim_fails:
        print(f"{m.name}: {claim_fails} claim(s) did not reach the guest: the harness, not Simurvan, is wrong here")
    print(f"{m.name}: {'PASS' if not v.failed else 'FAIL'} ({len(v.lines) - v.failed} passed, {v.failed} failed)")
    return 1 if v.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
