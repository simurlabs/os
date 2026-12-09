#!/usr/bin/env python3
"""The PCI devices Broadcom's `wl` takes (ADR 0068 decision 3), read from
the driver Arch ships: `packaging/hardware-coverage.sh` runs this on the
files of the snapshot's `broadcom-wl-dkms`; reads files, no network.

    broadcom-wl-ids.py WL_LINUX_C WLC_HYBRID_O

`wl`'s own PCI table (`wl_id_table` in `src/wl/sys/wl_linux.c`) names no
device: it is every network controller of the "other" class
(`PCI_CLASS_NETWORK_OTHER << 8`, mask `0xffff00`, so modules.alias says
`pci:v*d*sv*sd*bc02sc80i*`). Which of those `wl` drives is decided by its
probe: `wl_pci_probe` refuses anything that is not vendor 0x14e4, and
`wl_attach` refuses a device `wlc_chipmatch(vendor, device)` does not know.
`wlc_chipmatch` is in Broadcom's binary object, `wlc_hybrid.o_shipped`,
linked into the module DKMS builds. In 6.30.223.271 it is

    cmp  di, 0x14e4            ; vendor
    jne  no
    xor  eax, eax
  next:
    cmp  si, [rax + TABLE]     ; TABLE: R_X86_64_32S relocation into .rodata
    je   yes
    add  rax, 2
    cmp  rax, LENGTH           ; bytes: LENGTH / 2 device ids
    jne  next

so the device ids are LENGTH / 2 little-endian 16-bit words at TABLE. This
reads exactly that and refuses anything else, so a new `wl` whose function
or table changed shape stops the coverage data instead of being misread:

- the ELF object is 64-bit little-endian x86-64, relocatable;
- `wlc_chipmatch` is one defined function symbol;
- the function compares the vendor with 0x14e4, has exactly one
  `cmp rax, imm32` (the length) and exactly one relocation (the table),
  of type R_X86_64_32S or R_X86_64_32 against a symbol in a section that is
  in the file;
- the table lies inside that section, and its words are distinct, nonzero
  device ids that `wl_pci_probe`'s own filter (read from WL_LINUX_C)
  lets through.

Prints one device id per line, four lower-case hex digits, sorted.
"""

import re
import struct
import sys

R_X86_64_32 = 10
R_X86_64_32S = 11
VENDOR_CMP = bytes.fromhex("6681ffe414")  # cmp di, 0x14e4
LENGTH_CMP = re.compile(rb"\x48\x3d(....)", re.S)  # cmp rax, imm32


def die(msg):
    sys.exit(f"broadcom-wl-ids: {msg}")


class Elf:
    def __init__(self, data):
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
            die("not a 64-bit little-endian ELF object")
        e_type, e_machine = struct.unpack_from("<HH", data, 16)
        if e_type != 1 or e_machine != 62:
            die(f"not an x86-64 relocatable object (type {e_type}, machine {e_machine})")
        self.data = data
        shoff, = struct.unpack_from("<Q", data, 0x28)
        shentsize, shnum, shstrndx = struct.unpack_from("<HHH", data, 0x3A)
        if shentsize != 64 or shnum == 0 or shstrndx >= shnum:
            die("its section table cannot be read")
        self.sections = [
            dict(zip(("name", "type", "flags", "addr", "offset", "size", "link", "info",
                      "align", "entsize"),
                     struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize)))
            for i in range(shnum)
        ]
        names = self.sections[shstrndx]
        for s in self.sections:
            s["name"] = self.cstr(names["offset"] + s["name"])

    def cstr(self, at):
        end = self.data.index(b"\0", at)
        return self.data[at:end].decode("ascii", "replace")

    def body(self, s):
        if s["offset"] + s["size"] > len(self.data):
            die(f"section {s['name']} runs past the end of the file")
        return self.data[s["offset"]:s["offset"] + s["size"]]

    def symbols(self):
        tabs = [s for s in self.sections if s["type"] == 2]  # SHT_SYMTAB
        if len(tabs) != 1:
            die(f"{len(tabs)} symbol tables")
        tab = tabs[0]
        strtab = self.sections[tab["link"]]
        body = self.body(tab)
        out = []
        for i in range(len(body) // 24):
            name, info, _other, shndx, value, size = struct.unpack_from("<IBBHQQ", body, i * 24)
            out.append({"name": self.cstr(strtab["offset"] + name) if name else "",
                        "type": info & 0xF, "shndx": shndx, "value": value, "size": size})
        return tab, out


def probe_filter(wl_linux_c):
    """`wl_pci_probe`'s first test, as a predicate on a device id. The
    source must have it exactly as 6.30.223.271 has it: another shape is
    refused, not guessed at."""
    text = open(wl_linux_c, encoding="latin-1").read()
    table = re.search(r"wl_id_table\[\]\s*=\s*\{\s*\{\s*PCI_ANY_ID,\s*PCI_ANY_ID,\s*PCI_ANY_ID,"
                      r"\s*PCI_ANY_ID,\s*PCI_CLASS_NETWORK_OTHER\s*<<\s*8,\s*0xffff00,\s*0\s*\},"
                      r"\s*\{\s*0\s*\}\s*\};", text)
    if not table:
        die(f"{wl_linux_c}: wl_id_table is not the class-wide table this reads")
    want = ("(pdev->vendor != PCI_VENDOR_ID_BROADCOM) || "
            "(((pdev->device & 0xff00) != 0x4300) && (pdev->device != 0x576) && "
            "((pdev->device & 0xff00) != 0x4700) && "
            "((pdev->device < 43000) || (pdev->device > 43999)))")
    if want not in " ".join(text.split()):
        die(f"{wl_linux_c}: wl_pci_probe's vendor and device filter is not the one this reads")
    return lambda d: ((d & 0xFF00) == 0x4300 or d == 0x576 or (d & 0xFF00) == 0x4700
                      or 43000 <= d <= 43999)


def chipmatch_ids(obj):
    elf = Elf(open(obj, "rb").read())
    symtab, syms = elf.symbols()
    found = [s for s in syms if s["name"] == "wlc_chipmatch"]
    if len(found) != 1 or found[0]["type"] != 2 or not 0 < found[0]["shndx"] < len(elf.sections):
        die("wlc_chipmatch is not one defined function")
    fn = found[0]
    text_sec = elf.sections[fn["shndx"]]
    code = elf.body(text_sec)[fn["value"]:fn["value"] + fn["size"]]
    if len(code) != fn["size"] or fn["size"] == 0:
        die("wlc_chipmatch's code is not in its section")
    if code.count(VENDOR_CMP) != 1:
        die("wlc_chipmatch does not compare the vendor with 0x14e4 once")
    lengths = LENGTH_CMP.findall(code)
    if len(lengths) != 1:
        die(f"wlc_chipmatch has {len(lengths)} 'cmp rax, imm32' (its table's length), not one")
    length, = struct.unpack("<I", lengths[0])
    if length == 0 or length % 2:
        die(f"wlc_chipmatch's table is {length} bytes: not 16-bit device ids")

    # The one relocation inside the function: the table's address.
    relas = [s for s in elf.sections
             if s["type"] == 4 and s["info"] == fn["shndx"]]  # SHT_RELA for that section
    if len(relas) != 1 or elf.sections[relas[0]["link"]] is not symtab:
        die("the relocations of wlc_chipmatch's section cannot be read")
    body = elf.body(relas[0])
    inside = []
    for i in range(len(body) // 24):
        off, info, addend = struct.unpack_from("<QQq", body, i * 24)
        if fn["value"] <= off < fn["value"] + fn["size"]:
            inside.append((off, info & 0xFFFFFFFF, info >> 32, addend))
    if len(inside) != 1:
        die(f"wlc_chipmatch has {len(inside)} relocations, not one (its table)")
    _off, kind, symi, addend = inside[0]
    if kind not in (R_X86_64_32, R_X86_64_32S):
        die(f"wlc_chipmatch's table is reached by relocation type {kind}")
    target = syms[symi]
    if not 0 < target["shndx"] < len(elf.sections):
        die("wlc_chipmatch's table is not in this object")
    data_sec = elf.sections[target["shndx"]]
    at = target["value"] + addend
    data = elf.body(data_sec)
    if at < 0 or at + length > len(data):
        die(f"wlc_chipmatch's table ({length} bytes at {at:#x}) is outside {data_sec['name']}")
    return list(struct.unpack_from(f"<{length // 2}H", data, at))


def main():
    if len(sys.argv) != 3:
        die("usage: broadcom-wl-ids.py WL_LINUX_C WLC_HYBRID_O")
    passes = probe_filter(sys.argv[1])
    ids = chipmatch_ids(sys.argv[2])
    if len(set(ids)) != len(ids):
        die("wlc_chipmatch lists a device twice")
    bad = [f"{i:04x}" for i in ids if i == 0 or not passes(i)]
    if bad:
        die(f"wlc_chipmatch lists devices wl_pci_probe refuses: {' '.join(bad)}")
    for i in sorted(ids):
        print(f"{i:04x}")


if __name__ == "__main__":
    main()
