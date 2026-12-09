#!/usr/bin/env python3
"""A machine of the hardware harness (ADR 0068 decision 7), as data.

Each file in tests/e2e/hardware/machines/ is one real machine: what the
harness VM claims to be (its DMI strings, its CPU, a battery, PCI devices,
ACPI hardware ids) and what Simurvan must decide on it (the rows of the
hardware plan with their evidence, their packages and services,
doctor's words, and the desktop's notice). This module reads and checks such a file and turns its
claims into what QEMU needs. It is the one reader of the format: the VM
runner (tests/e2e/hardware-x86_64.sh), the fake PCI device server
(fakepci.py), the facts check (check.py) and the CI job's list of machines
all go through it; cargo test reads the same files with its own parser
(crates/simurvan-doctor/tests/hardware_harness.rs) and holds every
expectation to the matcher and to doctor before any VM runs.

    machine.py check FILE...          every problem of each file, exit 1 if any
    machine.py list DIR               the machines, as a JSON list (CI's matrix)
    machine.py cpu FILE               what goes after the -cpu model: ",vendor=..."
    machine.py ssdt FILE              the extra ACPI table's source (ASL), or nothing
    machine.py qemu-args FILE SOCKETS SSDT
                                      the -smbios, -device and -acpitable
                                      arguments, one per line

How each claim reaches the guest, and why that way:

* DMI: QEMU's -smbios type=1 (the system: sys_vendor, product_*) and
  type=2 (the board: board_*), which OVMF installs as the firmware's
  SMBIOS tables; Linux reads them into /sys/class/dmi/id.
* CPU: properties of QEMU's x86 CPU (vendor, family, model, stepping,
  model-id) and the hypervisor flag taken away, so /proc/cpuinfo says
  what the machine's own CPU says. Under KVM the instructions still run
  on the host's CPU: the claim is the identity Linux reads (CPUID), not
  the silicon.
* PCI: one vfio-user-pci device per claimed function, each served by
  fakepci.py: a configuration space with the claimed vendor, device,
  class and subsystem ids and nothing else (no BAR, no interrupt, no
  capability). The guest's PCI bus enumerates it like any device; a
  driver that binds its id finds nothing to drive and its probe fails.
* ACPI hardware ids and the battery: one extra table (-acpitable), an
  SSDT with a device per id (_HID, _STA present) and, for a laptop, a
  Control Method Battery (PNP0C0A) whose _BIF/_BST give fixed values, so
  the kernel's battery driver makes /sys/class/power_supply/BAT0.

Nothing in a file is invented: every claimed value comes from a real
machine, and the file names where (`sources`).
"""

from __future__ import annotations

import json
import re
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

# /sys/class/dmi/id fields the harness can claim, and where QEMU takes each.
DMI_FIELDS = {
    "sys_vendor": ("1", "manufacturer"),
    "product_name": ("1", "product"),
    "product_version": ("1", "version"),
    "product_family": ("1", "family"),
    "product_sku": ("1", "sku"),
    "board_vendor": ("2", "manufacturer"),
    "board_name": ("2", "product"),
    "board_version": ("2", "version"),
}

# The harness VM's own PCI functions (hardware-x86_64.sh pins each): the
# host bridge (00.0), the display (01.0), the network card the live system
# fetches its scripts through (02.0, virtio-net), the installed system's
# disk (03.0), the virtio-serial port the facts come back on (04.0) and
# the ICH9 functions (1f.*). A claimed function takes a slot from 05 to
# 1e, so the guest's addresses are the file's.
CLAIM_SLOTS = range(0x05, 0x1F)
SLOT_RE = re.compile(r"^0000:00:([0-9a-f]{2})\.([0-7])$")
# ACPI's _HID forms: a PNP id (three letters, four hex digits) or an ACPI
# id (four letters or digits, four hex digits).
HID_RE = re.compile(r"^(?:[A-Z]{3}[0-9A-F]{4}|[A-Z0-9]{4}[0-9A-F]{4})$")
ROW_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
CPU_VENDORS = ("GenuineIntel", "AuthenticAMD")
STATUSES = ("applied", "pending")
# What a value may hold: it goes into QEMU's option syntax, an ASL
# string, a sysfs file and one line of the runner's output.
SAFE_TEXT = re.compile(r"^[ -~]+$")
# One notification of the desktop's notice, as notify-send.sh writes it.
NOTICE_RE = re.compile(r"^\[(?:low|normal|critical)\] [^:]+: .+$")


class Invalid(Exception):
    """A machine file that is not right: every problem, one per line."""


@dataclass(frozen=True)
class Pci:
    slot: str
    vendor: int
    device: int
    pci_class: int
    subsystem_vendor: int
    subsystem_device: int
    revision: int

    @property
    def addr(self) -> str:
        """QEMU's addr= for it: `05.0`."""
        return self.slot.split(":", 2)[2]

    @property
    def name(self) -> str:
        """A name for its socket and its log lines: `pci-05.0`."""
        return "pci-" + self.addr

    def ids(self) -> str:
        return f"{self.vendor:04x}:{self.device:04x}"


@dataclass(frozen=True)
class Cpu:
    vendor: str
    family: int
    model: int
    stepping: int
    model_id: str
    hypervisor: bool


@dataclass(frozen=True)
class Row:
    id: str
    because: tuple[str, ...]
    status: str
    later: bool
    packages: tuple[str, ...]
    services: tuple[str, ...]


@dataclass(frozen=True)
class Machine:
    name: str
    what: str
    sources: tuple[str, ...]
    battery: bool
    dmi: dict[str, str]
    cpu: Cpu | None
    pci: tuple[Pci, ...]
    acpi: tuple[str, ...]
    rows: tuple[Row, ...]
    doctor: tuple[str, ...]
    # The desktop's notice (hardware-notice, run once with notify-send.sh
    # in front of notify-send): one line a notification, `[URGENCY] TITLE:
    # BODY`; none when it says nothing.
    notice: tuple[str, ...]
    path: Path = field(compare=False)


def _keys(where: str, table: dict, allowed: set[str], need: set[str], out: list[str]) -> None:
    for k in sorted(set(table) - allowed):
        out.append(f"{where}: unknown key {k!r}")
    for k in sorted(need - set(table)):
        out.append(f"{where}: {k!r} is missing")


def _text(where: str, v: object, out: list[str]) -> str:
    if not isinstance(v, str) or not v or not SAFE_TEXT.match(v) or v != v.strip():
        out.append(f"{where}: not one line of printable ASCII without spaces at its ends: {v!r}")
        return ""
    return v


def _int(where: str, v: object, lo: int, hi: int, out: list[str]) -> int:
    if not isinstance(v, int) or isinstance(v, bool) or not lo <= v <= hi:
        out.append(f"{where}: not a number from {lo:#x} to {hi:#x}: {v!r}")
        return 0
    return v


def _strs(where: str, v: object, out: list[str]) -> tuple[str, ...]:
    if not isinstance(v, list) or not all(isinstance(x, str) and x for x in v):
        out.append(f"{where}: not a list of words: {v!r}")
        return ()
    return tuple(v)


def load(path: str | Path) -> Machine:
    """The machine of `path`, checked whole; `Invalid` names every problem."""
    path = Path(path)
    out: list[str] = []
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
        raise Invalid(f"{path}: {e}") from None
    _keys(path.name, data, {"machine", "what", "sources", "battery", "dmi", "cpu", "pci", "acpi", "expect"},
          {"machine", "what", "sources", "expect"}, out)
    name = _text("machine", data.get("machine", ""), out)
    if name and name != path.stem:
        out.append(f"machine: {name!r} is not the file's name ({path.stem!r})")
    if name and not ROW_RE.match(name):
        out.append(f"machine: {name!r} is not lowercase words joined by hyphens")
    what = _text("what", data.get("what", ""), out)
    sources = _strs("sources", data.get("sources", []), out)
    if not sources:
        out.append("sources: every claimed fact says where it comes from; none given")
    battery = data.get("battery", False)
    if not isinstance(battery, bool):
        out.append(f"battery: not true or false: {battery!r}")
        battery = False

    dmi: dict[str, str] = {}
    raw = data.get("dmi", {})
    if not isinstance(raw, dict):
        out.append("dmi: not a table")
        raw = {}
    _keys("dmi", raw, set(DMI_FIELDS), set(), out)
    for k, v in raw.items():
        if k in DMI_FIELDS:
            dmi[k] = _text(f"dmi.{k}", v, out)

    cpu = None
    if "cpu" in data:
        c = data["cpu"]
        if not isinstance(c, dict):
            out.append("cpu: not a table")
        else:
            _keys("cpu", c, {"vendor", "family", "model", "stepping", "model_id", "hypervisor"},
                  {"vendor", "family", "model", "stepping", "model_id", "hypervisor"}, out)
            vendor = c.get("vendor", "")
            if vendor not in CPU_VENDORS:
                out.append(f"cpu.vendor: not one of {', '.join(CPU_VENDORS)}: {vendor!r}")
            hv = c.get("hypervisor")
            if not isinstance(hv, bool):
                out.append(f"cpu.hypervisor: not true or false: {hv!r}")
            cpu = Cpu(
                vendor=vendor,
                # CPUID's family is 8 bits of extended family over 15.
                family=_int("cpu.family", c.get("family"), 1, 0x10E, out),
                model=_int("cpu.model", c.get("model"), 0, 0xFF, out),
                stepping=_int("cpu.stepping", c.get("stepping"), 0, 0xF, out),
                model_id=_text("cpu.model_id", c.get("model_id", ""), out),
                hypervisor=hv is True,
            )

    pci: list[Pci] = []
    raw_pci = data.get("pci", [])
    if not isinstance(raw_pci, list):
        out.append("pci: not a list of [[pci]] tables")
        raw_pci = []
    for i, d in enumerate(raw_pci):
        where = f"pci[{i}]"
        if not isinstance(d, dict):
            out.append(f"{where}: not a table")
            continue
        _keys(where, d, {"slot", "vendor", "device", "class", "subsystem_vendor", "subsystem_device", "revision"},
              {"slot", "vendor", "device", "class"}, out)
        slot = d.get("slot", "")
        m = SLOT_RE.match(slot) if isinstance(slot, str) else None
        if not m:
            out.append(f"{where}.slot: not 0000:00:SS.F (lowercase hex): {slot!r}")
        elif int(m.group(1), 16) not in CLAIM_SLOTS:
            out.append(f"{where}.slot: {slot} is not free for a claim (the harness's own devices use the rest; 05 to 1e)")
        vendor = _int(f"{where}.vendor", d.get("vendor"), 0x0001, 0xFFFE, out)
        p = Pci(
            slot=slot if isinstance(slot, str) else "",
            vendor=vendor,
            device=_int(f"{where}.device", d.get("device"), 0, 0xFFFF, out),
            pci_class=_int(f"{where}.class", d.get("class"), 0, 0xFFFFFF, out),
            subsystem_vendor=_int(f"{where}.subsystem_vendor", d.get("subsystem_vendor", vendor), 0, 0xFFFF, out),
            subsystem_device=_int(f"{where}.subsystem_device", d.get("subsystem_device", 0), 0, 0xFFFF, out),
            revision=_int(f"{where}.revision", d.get("revision", 0), 0, 0xFF, out),
        )
        pci.append(p)
    slots = [p.slot for p in pci]
    for s in sorted({s for s in slots if slots.count(s) > 1}):
        out.append(f"pci: {s} is claimed twice")
    for p in pci:
        m = SLOT_RE.match(p.slot)
        if m and m.group(2) != "0" and f"0000:00:{m.group(1)}.0" not in slots:
            out.append(f"pci: {p.slot} needs function 0 of its slot (a guest scans a slot's other functions only when function 0 is there)")

    acpi: list[str] = []
    raw_acpi = data.get("acpi", [])
    if not isinstance(raw_acpi, list):
        out.append("acpi: not a list of [[acpi]] tables")
        raw_acpi = []
    for i, a in enumerate(raw_acpi):
        where = f"acpi[{i}]"
        if not isinstance(a, dict):
            out.append(f"{where}: not a table")
            continue
        _keys(where, a, {"hid"}, {"hid"}, out)
        hid = a.get("hid", "")
        if not isinstance(hid, str) or not HID_RE.match(hid):
            out.append(f"{where}.hid: not an ACPI or PNP hardware id (ABCD0123, PNP0C0A): {hid!r}")
        elif hid == "PNP0C0A":
            out.append(f"{where}.hid: PNP0C0A is the battery; say battery = true")
        else:
            acpi.append(hid)
    for h in sorted({h for h in acpi if acpi.count(h) > 1}):
        out.append(f"acpi: {h} is claimed twice")

    rows: list[Row] = []
    doctor: tuple[str, ...] = ()
    exp = data.get("expect", {})
    if not isinstance(exp, dict):
        out.append("expect: not a table")
        exp = {}
    _keys("expect", exp, {"row", "doctor", "notice"}, {"doctor", "notice"}, out)
    raw_rows = exp.get("row", [])
    if not isinstance(raw_rows, list):
        out.append("expect.row: not a list of [[expect.row]] tables")
        raw_rows = []
    for i, r in enumerate(raw_rows):
        where = f"expect.row[{i}]"
        if not isinstance(r, dict):
            out.append(f"{where}: not a table")
            continue
        _keys(where, r, {"id", "because", "status", "later", "packages", "services"},
              {"id", "because", "status", "later", "packages", "services"}, out)
        rid = r.get("id", "")
        if not isinstance(rid, str) or not ROW_RE.match(rid):
            out.append(f"{where}.id: not a row id: {rid!r}")
        status = r.get("status", "")
        if status not in STATUSES:
            out.append(f"{where}.status: not one of {', '.join(STATUSES)}: {status!r}")
        later = r.get("later")
        if not isinstance(later, bool):
            out.append(f"{where}.later: not true or false: {later!r}")
        elif later and status != "pending":
            out.append(f"{where}: later is only for a pending row")
        because = _strs(f"{where}.because", r.get("because"), out)
        if not because:
            out.append(f"{where}.because: a row fires for a reason; none given")
        rows.append(Row(
            id=rid if isinstance(rid, str) else "",
            because=because,
            status=status if isinstance(status, str) else "",
            later=later is True,
            packages=_strs(f"{where}.packages", r.get("packages"), out),
            services=_strs(f"{where}.services", r.get("services"), out),
        ))
    ids = [r.id for r in rows]
    for d in sorted({x for x in ids if ids.count(x) > 1}):
        out.append(f"expect.row: {d} is expected twice")
    raw_doc = exp.get("doctor", "")
    if not isinstance(raw_doc, str) or not raw_doc.strip():
        out.append("expect.doctor: doctor's hardware check, as it prints it, is missing")
    else:
        doctor = tuple(line.rstrip() for line in raw_doc.strip("\n").split("\n"))
        if not doctor[0].startswith(("[ ok ] hardware ", "[warn] hardware ", "[FAIL] hardware ")):
            out.append(f"expect.doctor: does not start with the hardware check's own line: {doctor[0]!r}")

    notice: tuple[str, ...] = ()
    raw_notice = exp.get("notice", "")
    if not isinstance(raw_notice, str):
        out.append("expect.notice: the desktop's notice, as text (\"\" when it says nothing), is not text")
    elif raw_notice.strip():
        notice = tuple(line.rstrip() for line in raw_notice.strip("\n").split("\n"))
        for line in notice:
            if not NOTICE_RE.match(line):
                out.append(f"expect.notice: not [low|normal|critical] TITLE: BODY: {line!r}")

    if out:
        raise Invalid("\n".join(f"{path}: {x}" for x in out))
    return Machine(
        name=name, what=what, sources=sources, battery=battery, dmi=dmi, cpu=cpu,
        pci=tuple(sorted(pci, key=lambda p: p.slot)), acpi=tuple(acpi), rows=tuple(rows),
        doctor=doctor, notice=notice, path=path,
    )


def qemu_value(v: str) -> str:
    """`v` as one value of QEMU's key=value,... option syntax (a comma is
    written twice there: MacBookPro16,1 is `MacBookPro16,,1`)."""
    return v.replace(",", ",,")


def cpu_props(m: Machine) -> str:
    """What follows the CPU model in -cpu: the claimed identity, or nothing
    when the machine claims no CPU (QEMU's, hypervisor flag and all)."""
    c = m.cpu
    if c is None:
        return ""
    s = (f",vendor={c.vendor},family={c.family},model={c.model},stepping={c.stepping}"
         f",model-id={qemu_value(c.model_id)}")
    if not c.hypervisor:
        s += ",-hypervisor"
    return s


def smbios_args(m: Machine) -> list[str]:
    by_type: dict[str, list[str]] = {}
    for f, v in m.dmi.items():
        t, key = DMI_FIELDS[f]
        by_type.setdefault(t, []).append(f"{key}={qemu_value(v)}")
    args: list[str] = []
    for t in sorted(by_type):
        args += ["-smbios", ",".join([f"type={t}", *by_type[t]])]
    return args


def socket_path(sockets: str | Path, p: Pci) -> Path:
    return Path(sockets) / f"{p.name}.sock"


def device_args(m: Machine, sockets: str | Path) -> list[str]:
    """A vfio-user-pci device for each claimed function, by JSON: its
    socket is a structure, which the key=value syntax cannot say."""
    args: list[str] = []
    addrs = [p.addr for p in m.pci]
    for p in m.pci:
        d: dict[str, object] = {
            "driver": "vfio-user-pci",
            "id": p.name,
            "socket": {"type": "unix", "path": str(socket_path(sockets, p))},
            "addr": p.addr,
        }
        slot, fn = p.addr.split(".")
        if fn == "0" and any(a.startswith(slot + ".") and a != p.addr for a in addrs):
            d["multifunction"] = True
        args += ["-device", json.dumps(d, separators=(",", ":"))]
    return args


def asl_string(v: str) -> str:
    return '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'


def ssdt(m: Machine) -> str:
    """The extra ACPI table's source: a device per claimed ACPI id, and a
    battery for a laptop. Empty when the machine claims neither."""
    if not m.acpi and not m.battery:
        return ""
    body: list[str] = []
    for i, hid in enumerate(m.acpi):
        body += [
            f"        Device (SH{i:02X})",
            "        {",
            f"            Name (_HID, {asl_string(hid)})",
            f"            Name (_UID, {i})",
            "            Method (_STA, 0, NotSerialized) { Return (0x0F) }",
            "        }",
        ]
    if m.battery:
        # A Control Method Battery (ACPI 6.5, 10.2.2): present, 46 Wh,
        # 80 % full, discharging; fixed values, enough for the kernel's
        # battery driver to make BAT0 a system battery (scope unset).
        body += [
            "        Device (BAT0)",
            "        {",
            '            Name (_HID, EisaId ("PNP0C0A"))',
            "            Name (_UID, One)",
            "            Method (_STA, 0, NotSerialized) { Return (0x1F) }",
            "            Method (_BIF, 0, NotSerialized)",
            "            {",
            "                Return (Package (0x0D)",
            "                {",
            "                    Zero, 46000, 45000, One, 11500, 2250, 450, 10, 10,",
            '                    "Harness", "0", "LION", "Simurvan hardware harness"',
            "                })",
            "            }",
            "            Method (_BST, 0, NotSerialized)",
            "            {",
            "                Return (Package (0x04) { One, 5000, 36000, 11500 })",
            "            }",
            "        }",
        ]
    return "\n".join([
        f"/* The hardware harness's claims for {m.name} (ADR 0068): tests/e2e/hardware/machine.py. */",
        'DefinitionBlock ("", "SSDT", 2, "SIMURV", "HWCLAIM", 0x00000001)',
        "{",
        "    Scope (\\_SB)",
        "    {",
        *body,
        "    }",
        "}",
        "",
    ])


def qemu_args(m: Machine, sockets: str | Path, ssdt_aml: str | Path | None) -> list[str]:
    args = smbios_args(m) + device_args(m, sockets)
    if ssdt(m):
        if not ssdt_aml:
            raise Invalid(f"{m.path}: claims ACPI ids or a battery, and no compiled table was given")
        args += ["-acpitable", f"file={qemu_value(str(ssdt_aml))}"]
    return args


def machines(directory: str | Path) -> list[Path]:
    return sorted(Path(directory).glob("*.toml"))


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, rest = argv[1], argv[2:]
    try:
        if cmd == "check" and rest:
            bad = 0
            for f in rest:
                try:
                    m = load(f)
                    print(f"ok {m.name}: {m.what}")
                except Invalid as e:
                    print(e, file=sys.stderr)
                    bad = 1
            return bad
        if cmd == "list" and len(rest) == 1:
            names = [load(p).name for p in machines(rest[0])]
            if not names:
                print(f"no machine in {rest[0]}", file=sys.stderr)
                return 1
            print(json.dumps(names))
            return 0
        if cmd == "cpu" and len(rest) == 1:
            print(cpu_props(load(rest[0])))
            return 0
        if cmd == "ssdt" and len(rest) == 1:
            sys.stdout.write(ssdt(load(rest[0])))
            return 0
        if cmd == "qemu-args" and len(rest) == 3:
            for a in qemu_args(load(rest[0]), rest[1], rest[2] or None):
                print(a)
            return 0
    except Invalid as e:
        print(e, file=sys.stderr)
        return 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
